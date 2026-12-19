import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';
import 'local_music.dart';
import 'session.dart';

/// Liste des playlists partagée par tous les écrans, gardée à jour après
/// chaque création, ajout, retrait, renommage ou suppression.
class PlaylistStore extends ChangeNotifier {
  final Session session;
  PlaylistStore(this.session) {
    _loadLocal();
    _loadPhone();
  }

  /// Toutes les playlists connues (y compris celles sans musique).
  List<JItem>? playlists;
  Object? error;

  /// Playlists que ce compte a le droit de voir (les playlists Spotify
  /// « __Compte__ … » des autres comptes sont exclues).
  /// Le nombre de morceaux et la liste [JItem.musicIds] comptent aussi les
  /// chansons du téléphone ajoutées sur cet appareil.
  Iterable<JItem>? get _mine =>
      playlists?.where((p) => p.visibleTo(session.username)).map(_withPhone);

  /// Toutes les playlists que ce compte voit (y compris vides ou vidéos).
  List<JItem>? get mine => _mine?.toList();

  /// Playlists affichées : les playlists locales (même vides), puis celles
  /// du serveur qui contiennent au moins un morceau de musique.
  List<JItem>? get visible {
    final server = _mine?.where((p) => (p.musicCount ?? 0) > 0);
    if (server == null) return null;
    return [...local, ...server];
  }

  /// Playlists proposées dans « Ajouter à une playlist » : celles qui ont de
  /// la musique, plus les playlists entièrement vides (fraîchement créées).
  /// Une playlist qui ne contient que des vidéos n'est jamais proposée, ni
  /// une playlist Spotify (verrouillée).
  List<JItem>? get pickable => _mine
      ?.where((p) => !p.isLocked)
      .where((p) => (p.musicCount ?? 0) > 0 || (p.childCount ?? 0) == 0)
      .toList();
  bool loading = false;

  /// Incrémenté à chaque changement du contenu d'une playlist, avec son id :
  /// l'écran d'une playlist ouverte s'en sert pour se recharger.
  int revision = 0;
  String? lastChangedId;

  /// Vrai si [playlists] vient de la copie gardée sur le téléphone.
  bool _fromCache = false;

  String get _cacheKey => 'playlists.cache.${session.client?.userId}';

  /// Hors connexion : la dernière liste reçue du serveur, gardée sur le
  /// téléphone (avec les morceaux de chaque playlist).
  Future<void> _loadCache() async {
    try {
      final text = (await SharedPreferences.getInstance()).getString(_cacheKey);
      if (text == null) {
        playlists ??= [];
      } else {
        playlists = [
          for (final e in jsonDecode(text) as List)
            JItem.fromJson((e as Map)['item'] as Map<String, dynamic>)
                .withMusic(((e['ids'] as List?) ?? const []).cast<String>()),
        ];
      }
      _fromCache = true;
    } catch (_) {
      playlists ??= [];
    }
  }

  Future<void> _saveCache(List<JItem> list) async {
    if (kIsWeb) return;
    try {
      await (await SharedPreferences.getInstance()).setString(
        _cacheKey,
        jsonEncode([
          for (final p in list)
            {'item': p.toJson(), 'ids': p.musicIds ?? const <String>[]},
        ]),
      );
    } catch (_) {}
  }

  Future<void> refresh() async {
    final c = session.client;
    if (c == null) return;
    // Souvent appelé pendant la construction d'un écran (initState) :
    // prévenir les écrans à ce moment-là fait perdre la mise à jour de fin
    // de chargement (liste qui tourne sans fin). On attend la fin de la
    // construction.
    final online = !session.offline;
    if (online) loading = true; // évite deux chargements en même temps
    await Future<void>.microtask(() {});
    if (!online) {
      await _loadCache();
      error = null;
      notifyListeners();
      return;
    }
    error = null;
    notifyListeners();
    try {
      final list = await c.playlists();
      playlists = list;
      _fromCache = false;
      await _saveCache(list);
      _convertPending = _local.isNotEmpty;
    } catch (e) {
      error = e;
      // Copie hors connexion : on montre l'erreur (et « Réessayer ») plutôt
      // qu'une liste peut-être incomplète.
      if (_fromCache) {
        playlists = null;
        _fromCache = false;
      }
    } finally {
      loading = false;
      notifyListeners();
    }
    if (_convertPending) {
      _convertPending = false;
      await _convertLocal();
    }
  }

  bool _convertPending = false;

  Future<void> ensureLoaded() async {
    if (loading) return;
    // Copie hors connexion : on recharge depuis le serveur dès que possible.
    if (playlists == null || (_fromCache && !session.offline)) await refresh();
  }

  void _changed(String playlistId) {
    revision++;
    lastChangedId = playlistId;
  }

  // ---- Anciennes playlists locales (version 1.8.0) ----
  //
  // Gardées sur ce téléphone seulement, elles mélangeaient chansons du
  // téléphone et morceaux du serveur. On n'en crée plus : dès que le serveur
  // répond, chacune devient une playlist du serveur ([_convertLocal]), ses
  // chansons du téléphone y restant attachées sur cet appareil. En attendant
  // (hors connexion), elles restent visibles et utilisables.
  // Identifiant : « localpl:… ».

  static const _localPrefix = 'localpl:';
  static const _localKey = 'playlists.local';

  /// Vrai sur Android (les playlists locales n'existent que là).
  static bool get localSupported => LocalMusic.supported;

  static bool isLocalPlaylist(String? id) =>
      id != null && id.startsWith(_localPrefix);

  final List<_LocalPlaylist> _local = [];

  /// Playlists locales, par nom.
  List<JItem> get local =>
      [for (final l in _local) l.asItem()]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Future<void> _loadLocal() async {
    if (!localSupported) return;
    try {
      final text = (await SharedPreferences.getInstance()).getString(_localKey);
      if (text == null) return;
      _local
        ..clear()
        ..addAll([
          for (final e in jsonDecode(text) as List)
            _LocalPlaylist.fromJson(e as Map<String, dynamic>),
        ]);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveLocal() async {
    await (await SharedPreferences.getInstance()).setString(
      _localKey,
      jsonEncode([for (final l in _local) l.toJson()]),
    );
  }

  _LocalPlaylist _localOf(String id) => _local.firstWhere(
    (l) => l.id == id,
    orElse: () => throw StateError('Playlist locale introuvable'),
  );

  /// Playlist locale portant déjà le nom [name] (casse ignorée), ou null.
  JItem? localByName(String name, {String? excludeId}) {
    final n = name.trim().toLowerCase();
    for (final l in _local) {
      if (l.id != excludeId && l.name.trim().toLowerCase() == n) {
        return l.asItem();
      }
    }
    return null;
  }

  Future<void> _localChanged(String id) async {
    _changed(id);
    notifyListeners();
    await _saveLocal();
  }

  /// Convertit les anciennes playlists locales en playlists du serveur
  /// (privées) : leurs morceaux du serveur y sont vraiment ajoutés, leurs
  /// chansons du téléphone y restent attachées sur cet appareil, à la même
  /// place. Une playlist du serveur modifiable portant déjà ce nom est
  /// complétée plutôt que doublée. En cas d'échec, on réessaiera plus tard.
  Future<void> _convertLocal() async {
    final c = session.client;
    if (c == null || _converting) return;
    _converting = true;
    var done = 0;
    try {
      for (final l in List.of(_local)) {
        final n = l.name.trim().toLowerCase();
        final existing = _mine
            ?.where((p) => !p.isLocked)
            .where((p) => p.displayName.trim().toLowerCase() == n)
            .firstOrNull;
        final id =
            existing?.id ??
            await c.createPlaylist(
              PlaylistRules.serverName(l.name, privateFor: session.username),
            );
        await _fill(id, l.items);
        _local.remove(l);
        _changed(id);
        await _saveLocal();
        await _savePhone();
        done++;
      }
    } catch (_) {
      // Réseau ou serveur : nouvel essai au prochain chargement.
    }
    try {
      // Liste à jour (nouvelles playlists) ; pendant ce rechargement,
      // [_converting] empêche de relancer la conversion.
      if (done > 0) await refresh();
    } finally {
      _converting = false;
    }
  }

  bool _converting = false;

  /// Ajoute [items] à la fin de la playlist du serveur [id], dans cet ordre :
  /// les morceaux du serveur y sont envoyés, les chansons du téléphone
  /// restent sur cet appareil, chacune à sa place entre eux.
  Future<void> _fill(String id, List<JItem> items) async {
    final c = session.client!;
    final before = await tracksOf(id);
    final ids = [
      for (final t in items)
        if (!LocalMusic.isLocal(t.id)) t.id,
    ];
    // Le serveur limite la longueur des adresses : on envoie par paquets.
    for (var i = 0; i < ids.length; i += 100) {
      await c.addToPlaylist(id, ids.skip(i).take(100).toList());
    }
    if (ids.length == items.length) return; // aucune chanson du téléphone
    final fresh = ids.isEmpty ? const <JItem>[] : await c.playlistTracks(id);
    final added = fresh.skip(fresh.length - ids.length).iterator;
    final order = [
      ...before,
      for (final t in items)
        if (LocalMusic.isLocal(t.id))
          _PhoneEntry.stamp(t)
        else if (added.moveNext())
          added.current,
    ];
    _reanchor(id, order);
    await _savePhone();
  }

  // ---- Chansons du téléphone dans les playlists du serveur ----
  //
  // Le serveur ne connaît pas les chansons du téléphone : elles sont gardées
  // sur cet appareil, rattachées à la playlist du serveur. Chacune retient le
  // morceau du serveur qu'elle suit ([_PhoneEntry.after], identifiant
  // d'entrée de la playlist, et [_PhoneEntry.afterTrack], identifiant du
  // morceau, utile hors connexion) pour garder sa place dans la liste.

  static const _phoneKey = 'playlists.phone';

  final Map<String, List<_PhoneEntry>> _phone = {};

  Future<void> _loadPhone() async {
    if (!localSupported) return;
    try {
      final text = (await SharedPreferences.getInstance()).getString(_phoneKey);
      if (text == null) return;
      _phone.clear();
      (jsonDecode(text) as Map).forEach((k, v) {
        _phone[k as String] = [
          for (final e in v as List)
            _PhoneEntry.fromJson(e as Map<String, dynamic>),
        ];
      });
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _savePhone() async {
    _phone.removeWhere((_, v) => v.isEmpty);
    await (await SharedPreferences.getInstance()).setString(
      _phoneKey,
      jsonEncode({
        for (final e in _phone.entries)
          e.key: [for (final p in e.value) p.toJson()],
      }),
    );
  }

  /// [p] avec ses chansons du téléphone comptées.
  JItem _withPhone(JItem p) {
    final extra = _phone[p.id];
    if (extra == null || extra.isEmpty) return p;
    final server = [
      for (final id in p.musicIds ?? const <String>[])
        JItem(id: id, name: '', type: 'Audio'),
    ];
    return p.withMusic([for (final t in withPhone(p.id, server)) t.id]);
  }

  /// Vrai si la playlist [playlistId] contient des chansons du téléphone.
  bool hasPhoneSongs(String playlistId) =>
      _phone[playlistId]?.isNotEmpty ?? false;

  /// Les morceaux [server] de la playlist (dans l'ordre du serveur) avec ses
  /// chansons du téléphone remises à leur place. Une chanson dont le morceau
  /// de repère n'est plus là va à la fin.
  List<JItem> withPhone(String playlistId, List<JItem> server) {
    final extra = _phone[playlistId];
    if (extra == null || extra.isEmpty) return server;
    final byEntry = <String, int>{};
    final byTrack = <String, int>{};
    for (var i = 0; i < server.length; i++) {
      final e = server[i].playlistItemId;
      if (e != null) byEntry.putIfAbsent(e, () => i);
      byTrack.putIfAbsent(server[i].id, () => i);
    }
    // -1 : au début ; server.length : à la fin.
    final after = <int, List<JItem>>{};
    for (final e in extra) {
      final at = e.after == null && e.afterTrack == null
          ? -1
          : byEntry[e.after] ?? byTrack[e.afterTrack] ?? server.length;
      (after[at] ??= []).add(e.item);
    }
    return [
      ...?after[-1],
      for (var i = 0; i < server.length; i++) ...[server[i], ...?after[i]],
      ...?after[server.length],
    ];
  }

  /// Retient la place des chansons du téléphone d'après [order], la liste
  /// complète de la playlist (morceaux du serveur et chansons du téléphone).
  void _reanchor(String playlistId, List<JItem> order) {
    JItem? last;
    final list = <_PhoneEntry>[];
    for (final t in order) {
      if (LocalMusic.isLocal(t.id)) {
        list.add(_PhoneEntry(last?.playlistItemId, last?.id, t));
      } else {
        last = t;
      }
    }
    _phone[playlistId] = list;
  }

  @visibleForTesting
  void debugReanchor(String playlistId, List<JItem> order) =>
      _reanchor(playlistId, order);

  /// Playlist (locale ou du serveur) d'identifiant [id], si connue.
  JItem? byId(String id) => isLocalPlaylist(id)
      ? local.where((p) => p.id == id).firstOrNull
      : _mine?.where((p) => p.id == id).firstOrNull;

  /// Morceaux d'une playlist, dans l'ordre (avec, pour une playlist du
  /// serveur, ses chansons du téléphone).
  Future<List<JItem>> tracksOf(String playlistId) async {
    if (isLocalPlaylist(playlistId)) {
      return List.of(_localOf(playlistId).items);
    }
    return withPhone(
      playlistId,
      await session.client!.playlistTracks(playlistId),
    );
  }

  /// Crée une playlist (éventuellement déjà remplie) et renvoie son id.
  /// [private] : visible seulement par ce compte (préfixe « _-Compte-_ »).
  Future<String> create(
    String name, {
    List<JItem> tracks = const [],
    bool private = false,
  }) async {
    final id = await session.client!.createPlaylist(
      PlaylistRules.serverName(
        name,
        privateFor: private ? session.username : null,
      ),
    );
    if (tracks.isNotEmpty) await _fill(id, tracks);
    _changed(id);
    await refresh();
    return id;
  }

  /// Copie [source] (ex. une playlist Spotify verrouillée) dans une nouvelle
  /// playlist modifiable nommée [name]. Renvoie l'id de la copie.
  Future<String> clone(
    JItem source,
    String name, {
    bool private = false,
  }) async {
    // Avec ses chansons du téléphone, à la même place.
    final tracks = await tracksOf(source.id);
    return create(name, tracks: tracks, private: private);
  }

  /// Rend [p] privée (visible seulement par ce compte) ou publique.
  Future<void> setPrivate(JItem p, bool private) async {
    await session.client!.renamePlaylist(
      p.id,
      PlaylistRules.serverName(
        p.displayName,
        privateFor: private ? session.username : null,
      ),
    );
    await refresh();
  }

  Future<void> add(String playlistId, List<JItem> tracks) async {
    if (tracks.isEmpty) return;
    if (isLocalPlaylist(playlistId)) {
      _localOf(playlistId).add(tracks);
      return _localChanged(playlistId);
    }
    final phone = tracks.where((t) => LocalMusic.isLocal(t.id)).toList();
    final server = tracks.where((t) => !LocalMusic.isLocal(t.id)).toList();
    // Le serveur limite la longueur des adresses : on envoie par paquets.
    for (var i = 0; i < server.length; i += 100) {
      final chunk = server.skip(i).take(100).map((t) => t.id).toList();
      await session.client!.addToPlaylist(playlistId, chunk);
    }
    if (phone.isNotEmpty) {
      // À la fin : après le dernier morceau du serveur.
      JItem? last;
      if (!session.offline) {
        try {
          last = (await session.client!.playlistTracks(playlistId)).lastOrNull;
        } catch (_) {}
      }
      final lastId =
          last?.id ??
          playlists
              ?.where((p) => p.id == playlistId)
              .firstOrNull
              ?.musicIds
              ?.lastOrNull;
      (_phone[playlistId] ??= []).addAll([
        for (final t in phone)
          _PhoneEntry(last?.playlistItemId, lastId, _PhoneEntry.stamp(t)),
      ]);
      await _savePhone();
    }
    _changed(playlistId);
    if (server.isEmpty) {
      notifyListeners();
    } else {
      await refresh();
    }
  }

  Future<void> remove(String playlistId, List<JItem> entries) async {
    if (isLocalPlaylist(playlistId)) {
      final gone = entries.map((t) => t.playlistItemId).toSet();
      _localOf(playlistId).items
          .removeWhere((t) => gone.contains(t.playlistItemId));
      return _localChanged(playlistId);
    }
    final phone = entries
        .where((t) => LocalMusic.isLocal(t.id))
        .map((t) => t.playlistItemId)
        .toSet();
    final ids = entries
        .where((t) => !LocalMusic.isLocal(t.id))
        .map((t) => t.playlistItemId)
        .whereType<String>()
        .toList();
    if (ids.isNotEmpty) {
      // Les chansons du téléphone qui suivaient un morceau retiré suivent
      // désormais le morceau d'avant.
      final extra = _phone[playlistId];
      if (extra != null && extra.isNotEmpty) {
        final gone = ids.toSet();
        final order = (await tracksOf(playlistId))
            .where((t) => !gone.contains(t.playlistItemId))
            .toList();
        _reanchor(playlistId, order);
      }
      await session.client!.removeFromPlaylist(playlistId, ids);
    }
    if (phone.isNotEmpty) {
      _phone[playlistId]?.removeWhere(
        (e) => phone.contains(e.item.playlistItemId),
      );
    }
    if (phone.isNotEmpty || ids.isNotEmpty) await _savePhone();
    _changed(playlistId);
    if (ids.isEmpty) {
      notifyListeners();
    } else {
      await refresh();
    }
  }

  Future<void> move(String playlistId, JItem entry, int newIndex) async {
    if (isLocalPlaylist(playlistId)) {
      final items = _localOf(playlistId).items;
      final from = items.indexWhere(
        (t) => t.playlistItemId == entry.playlistItemId,
      );
      if (from < 0) return;
      final t = items.removeAt(from);
      items.insert(newIndex.clamp(0, items.length), t);
      return _localChanged(playlistId);
    }
    final order = await tracksOf(playlistId);
    final from = order.indexWhere(
      (t) => t.playlistItemId == entry.playlistItemId,
    );
    if (from < 0) return;
    final t = order.removeAt(from);
    order.insert(newIndex.clamp(0, order.length), t);
    return reorder(playlistId, t, order);
  }

  /// Déplace [entry] : [order] est la playlist complète dans son nouvel
  /// ordre (morceaux du serveur et chansons du téléphone).
  Future<void> reorder(
    String playlistId,
    JItem entry,
    List<JItem> order,
  ) async {
    if (isLocalPlaylist(playlistId)) {
      return move(playlistId, entry, order.indexOf(entry));
    }
    if (!LocalMusic.isLocal(entry.id)) {
      final id = entry.playlistItemId;
      if (id == null) return;
      // Place parmi les seuls morceaux du serveur.
      final at = order
          .where((t) => !LocalMusic.isLocal(t.id))
          .toList()
          .indexWhere((t) => t.playlistItemId == id);
      await session.client!.movePlaylistItem(playlistId, id, at);
    }
    if (hasPhoneSongs(playlistId)) {
      _reanchor(playlistId, order);
      await _savePhone();
    }
    _changed(playlistId);
    notifyListeners();
  }

  /// Renomme [p] en gardant son statut privé ou public.
  Future<void> rename(JItem p, String name) async {
    if (isLocalPlaylist(p.id)) {
      _localOf(p.id).name = name.trim();
      return _localChanged(p.id);
    }
    await session.client!.renamePlaylist(
      p.id,
      PlaylistRules.serverName(name, privateFor: p.privateOwner),
    );
    await refresh();
  }

  Future<void> delete(String playlistId) async {
    if (isLocalPlaylist(playlistId)) {
      _local.removeWhere((l) => l.id == playlistId);
      return _localChanged(playlistId);
    }
    await session.client!.deletePlaylist(playlistId);
    if (_phone.remove(playlistId) != null) await _savePhone();
    playlists?.removeWhere((p) => p.id == playlistId);
    notifyListeners();
    await refresh();
  }

  void clear() {
    playlists = null;
    error = null;
    notifyListeners();
  }
}

/// Playlist locale : nom et morceaux, chacun avec son propre identifiant
/// d'entrée ([JItem.playlistItemId]) pour pouvoir retirer ou déplacer un
/// morceau présent deux fois.
class _LocalPlaylist {
  final String id;
  String name;
  final List<JItem> items;
  _LocalPlaylist(this.id, this.name, this.items);

  static int _seq = 0;

  void add(List<JItem> tracks) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    for (final t in tracks) {
      items.add(
        JItem.fromJson({...t.toJson(), 'PlaylistItemId': 'e$stamp-${_seq++}'}),
      );
    }
  }

  factory _LocalPlaylist.fromJson(Map<String, dynamic> j) =>
      _LocalPlaylist(j['id'] as String, j['name'] as String, [
        for (final e in (j['items'] as List? ?? const []))
          JItem.fromJson(e as Map<String, dynamic>),
      ]);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'items': [
      for (final t in items)
        {...t.toJson(), 'PlaylistItemId': ?t.playlistItemId},
    ],
  };

  /// La playlist telle qu'affichée dans les listes (pochette : celle du
  /// premier morceau qui en a une).
  JItem asItem() {
    final cover = items.map((t) => t.imageItemId).nonNulls.firstOrNull;
    return JItem(
      id: id,
      name: name,
      type: 'Playlist',
      childCount: items.length,
      albumId: cover,
      albumPrimaryImageTag: cover == null ? null : 'local',
    ).withMusic([for (final t in items) t.id]);
  }
}

/// Chanson du téléphone dans une playlist du serveur : gardée sur cet
/// appareil, avec le morceau du serveur qu'elle suit (null : au début).
class _PhoneEntry {
  final String? after; // identifiant d'entrée dans la playlist du serveur
  final String? afterTrack; // identifiant du morceau (hors connexion)
  final JItem item; // la chanson, avec son propre identifiant d'entrée
  _PhoneEntry(this.after, this.afterTrack, this.item);

  static int _seq = 0;

  /// Copie de la chanson [t] avec son propre identifiant d'entrée (pour
  /// retirer ou déplacer une chanson présente deux fois).
  static JItem stamp(JItem t) => JItem.fromJson({
    ...t.toJson(),
    'PlaylistItemId': 'p${DateTime.now().microsecondsSinceEpoch}-${_seq++}',
  });

  factory _PhoneEntry.fromJson(Map<String, dynamic> j) => _PhoneEntry(
    j['after'] as String?,
    j['afterTrack'] as String?,
    JItem.fromJson(j['item'] as Map<String, dynamic>),
  );

  Map<String, dynamic> toJson() => {
    'after': ?after,
    'afterTrack': ?afterTrack,
    'item': {...item.toJson(), 'PlaylistItemId': ?item.playlistItemId},
  };
}
