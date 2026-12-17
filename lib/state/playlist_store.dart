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
  }

  /// Toutes les playlists connues (y compris celles sans musique).
  List<JItem>? playlists;
  Object? error;

  /// Playlists que ce compte a le droit de voir (les playlists Spotify
  /// « __Compte__ … » des autres comptes sont exclues).
  Iterable<JItem>? get _mine =>
      playlists?.where((p) => p.visibleTo(session.username));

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
  }

  Future<void> ensureLoaded() async {
    if (loading) return;
    // Copie hors connexion : on recharge depuis le serveur dès que possible.
    if (playlists == null || (_fromCache && !session.offline)) await refresh();
  }

  void _changed(String playlistId) {
    revision++;
    lastChangedId = playlistId;
  }

  // ---- Playlists locales : gardées sur ce téléphone seulement ----
  //
  // Elles peuvent mélanger des chansons du téléphone (onglet Local) et des
  // morceaux du serveur Jellyfin. Identifiant : « localpl:… ».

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

  /// Crée une playlist locale (éventuellement remplie) et renvoie son id.
  Future<String> createLocal(String name, {List<JItem> tracks = const []}) {
    final l = _LocalPlaylist(
      '$_localPrefix${DateTime.now().microsecondsSinceEpoch}',
      name.trim(),
      [],
    );
    _local.add(l);
    l.add(tracks);
    return _localChanged(l.id).then((_) => l.id);
  }

  Future<void> _localChanged(String id) async {
    _changed(id);
    notifyListeners();
    await _saveLocal();
  }

  /// Playlist (locale ou du serveur) d'identifiant [id], si connue.
  JItem? byId(String id) => isLocalPlaylist(id)
      ? local.where((p) => p.id == id).firstOrNull
      : playlists?.where((p) => p.id == id).firstOrNull;

  /// Morceaux d'une playlist (locale ou du serveur), dans l'ordre.
  Future<List<JItem>> tracksOf(String playlistId) async {
    if (isLocalPlaylist(playlistId)) {
      return List.of(_localOf(playlistId).items);
    }
    return session.client!.playlistTracks(playlistId);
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
    if (tracks.isNotEmpty) {
      await add(id, tracks); // par paquets : la liste peut être longue
    } else {
      _changed(id);
      await refresh();
    }
    return id;
  }

  /// Copie [source] (ex. une playlist Spotify verrouillée) dans une nouvelle
  /// playlist modifiable nommée [name]. Renvoie l'id de la copie.
  Future<String> clone(
    JItem source,
    String name, {
    bool private = false,
  }) async {
    final tracks = await session.client!.playlistTracks(source.id);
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
    if (tracks.any((t) => LocalMusic.isLocal(t.id))) {
      throw StateError(
        'les chansons du téléphone ne peuvent aller que dans une playlist '
        'locale',
      );
    }
    // Le serveur limite la longueur des adresses : on envoie par paquets.
    for (var i = 0; i < tracks.length; i += 100) {
      final chunk = tracks.skip(i).take(100).map((t) => t.id).toList();
      await session.client!.addToPlaylist(playlistId, chunk);
    }
    _changed(playlistId);
    await refresh();
  }

  Future<void> remove(String playlistId, List<JItem> entries) async {
    if (isLocalPlaylist(playlistId)) {
      final gone = entries.map((t) => t.playlistItemId).toSet();
      _localOf(playlistId).items
          .removeWhere((t) => gone.contains(t.playlistItemId));
      return _localChanged(playlistId);
    }
    final ids = entries
        .map((t) => t.playlistItemId)
        .whereType<String>()
        .toList();
    if (ids.isEmpty) return;
    await session.client!.removeFromPlaylist(playlistId, ids);
    _changed(playlistId);
    await refresh();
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
    final id = entry.playlistItemId;
    if (id == null) return;
    await session.client!.movePlaylistItem(playlistId, id, newIndex);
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
