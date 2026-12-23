import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../device.dart';
import '../api/jellyfin_client.dart';
import '../models.dart';
import 'download_notification.dart';
import 'session.dart';

/// Un morceau téléchargé sur le téléphone.
class DownloadEntry {
  final JItem track;
  final String file; // chemin du fichier audio
  final int bytes;

  /// Débit choisi (kb/s), ou null pour le fichier original.
  final int? kbps;

  const DownloadEntry({
    required this.track,
    required this.file,
    required this.bytes,
    this.kbps,
  });

  Map<String, dynamic> toJson() => {
    'track': track.toJson(),
    'file': file,
    'bytes': bytes,
    'kbps': kbps,
  };

  static DownloadEntry fromJson(Map<String, dynamic> j) => DownloadEntry(
    track: JItem.fromJson(j['track'] as Map<String, dynamic>),
    file: j['file'] as String,
    bytes: (j['bytes'] as num?)?.toInt() ?? 0,
    kbps: (j['kbps'] as num?)?.toInt(),
  );
}

/// Une playlist téléchargée : son nom et l'ordre de ses morceaux.
class DownloadedPlaylist {
  final String id;
  final String name;
  final List<String> trackIds;
  const DownloadedPlaylist(this.id, this.name, this.trackIds);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'tracks': trackIds};

  static DownloadedPlaylist fromJson(Map<String, dynamic> j) =>
      DownloadedPlaylist(
        j['id'] as String,
        j['name'] as String,
        ((j['tracks'] as List?) ?? const []).cast<String>(),
      );
}

/// Morceaux d'une liste présents sur le téléphone.
enum OfflineState { none, partial, complete }

class _Job {
  final JItem track;
  final int? kbps;
  const _Job(this.track, this.kbps);
}

/// Morceaux téléchargés pour l'écoute sans connexion (téléphone seulement :
/// un navigateur ne garde pas de fichiers durablement).
///
/// Les fichiers sont dans le dossier privé de l'application (supprimés avec
/// elle) ; un index JSON garde les informations des morceaux pour pouvoir
/// les afficher et les lire hors connexion.
class DownloadStore extends ChangeNotifier {
  final Session session;
  DownloadStore(this.session);

  bool get supported => !kIsWeb;

  Directory? _dir;
  final Map<String, DownloadEntry> entries = {};
  final Map<String, DownloadedPlaylist> playlists = {};

  /// Pochettes enregistrées : id de l'image → chemin du fichier.
  final Map<String, String> covers = {};

  // File d'attente des téléchargements.
  final List<_Job> _queue = [];
  JItem? current;
  double currentProgress = 0; // 0 à 1, ou -1 si inconnu
  int done = 0;
  int failed = 0;
  int total = 0;
  bool _running = false;
  bool _cancelled = false;
  final http.Client _http = http.Client();

  bool get busy => _running;

  /// Incrémenté à chaque changement des fichiers (pour recalculer la place).
  int revision = 0;

  Future<void> init() async {
    if (!supported) return;
    // Bouton « Arrêter » de la notification.
    DownloadNotification.onCancel(cancel);
    try {
      // Ordinateur : pas dans « Documents », visible de l'utilisateur.
      final base = isDesktop
          ? await getApplicationSupportDirectory()
          : await getApplicationDocumentsDirectory();
      _dir = Directory('${base.path}/downloads');
      await Directory('${_dir!.path}/covers').create(recursive: true);
      final index = File('${_dir!.path}/index.json');
      if (await index.exists()) {
        final j =
            jsonDecode(await index.readAsString()) as Map<String, dynamic>;
        for (final e in (j['tracks'] as List? ?? const [])) {
          final d = DownloadEntry.fromJson(e as Map<String, dynamic>);
          if (File(d.file).existsSync()) entries[d.track.id] = d;
        }
        for (final p in (j['playlists'] as List? ?? const [])) {
          final d = DownloadedPlaylist.fromJson(p as Map<String, dynamic>);
          playlists[d.id] = d;
        }
        (j['covers'] as Map? ?? const {}).forEach((k, v) {
          if (File(v as String).existsSync()) covers[k as String] = v;
        });
        _fullSearchAt = DateTime.tryParse('${j['fullSearchAt']}');
      }
    } catch (e) {
      debugPrint('Téléchargements : index illisible ($e)');
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final dir = _dir;
    if (dir == null) return;
    final j = {
      'tracks': [for (final e in entries.values) e.toJson()],
      'playlists': [for (final p in playlists.values) p.toJson()],
      'covers': covers,
      'fullSearchAt': ?_fullSearchAt?.toIso8601String(),
    };
    final tmp = File('${dir.path}/index.json.tmp');
    await tmp.writeAsString(jsonEncode(j));
    await tmp.rename('${dir.path}/index.json');
  }

  bool isDownloaded(String trackId) => entries.containsKey(trackId);

  // ---- Morceaux dont l'identifiant a changé sur le serveur ----
  //
  // Jellyfin tire l'identifiant d'un morceau de l'adresse de son fichier :
  // un fichier déplacé, renommé ou converti devient un « nouveau » morceau.
  // On rattache alors le téléchargement au nouveau, sans retélécharger.

  bool _relinking = false;
  bool _relinked = false;

  /// Dernière recherche dans toute la bibliothèque (une par jour au plus :
  /// la liste complète est longue).
  DateTime? _fullSearchAt;

  /// Rattache les téléchargements que le serveur ne connaît plus à leur
  /// nouveau morceau. Ceux qui ne sont pas reconnus restent tels quels.
  Future<void> relink(JellyfinClient client) async {
    if (_relinking || _relinked || entries.isEmpty) return;
    _relinking = true;
    try {
      final ids = [...entries.keys, ...playlists.keys];
      final known = <String>{};
      for (var i = 0; i < ids.length; i += 100) {
        final batch = ids.sublist(i, (i + 100).clamp(0, ids.length));
        known.addAll((await client.itemsByIds(batch)).map((t) => t.id));
      }
      final missing = {
        for (final id in entries.keys)
          if (!known.contains(id)) id,
      };
      if (ids.every(known.contains)) {
        _relinked = true;
        return;
      }
      // D'abord parmi les morceaux de la playlist du même nom.
      final server = [
        for (final p in await client.playlists())
          if (p.visibleTo(session.username)) p,
      ];
      final moved = <String, JItem>{};
      // Chaque nouveau morceau ne sert qu'une fois : une playlist peut
      // contenir deux fichiers de la même chanson.
      final taken = <String>{};
      JItem? find(JItem old, List<JItem> pool) => matchMoved(old, [
        for (final t in pool)
          if (!taken.contains(t.id)) t,
      ], entries.keys.toSet());
      final movedPlaylists = <String, JItem>{};
      for (final d in playlists.values.toList()) {
        final p =
            server.where((p) => p.id == d.id).firstOrNull ??
            server.where((p) => p.displayName == d.name).firstOrNull;
        if (p == null) continue;
        if (p.id != d.id) movedPlaylists[d.id] = p;
        if (!d.trackIds.any(missing.contains)) continue;
        final tracks = await client.playlistTracks(p.id);
        for (var i = 0; i < d.trackIds.length; i++) {
          final id = d.trackIds[i];
          final old = entries[id]?.track;
          if (old == null || !missing.contains(id) || moved.containsKey(id)) {
            continue;
          }
          final t =
              find(old, tracks) ??
              // Titre corrigé : même place, même artiste, même durée.
              (tracks.length == d.trackIds.length &&
                      !taken.contains(tracks[i].id) &&
                      _sameArtist(old, tracks[i]) &&
                      _closeDuration(old, tracks[i], 1)
                  ? tracks[i]
                  : null);
          if (t != null) {
            moved[id] = t;
            taken.add(t.id);
          }
        }
      }
      // Puis dans toute la bibliothèque.
      final left = missing.where((id) => !moved.containsKey(id)).toList();
      final last = _fullSearchAt;
      if (left.isNotEmpty &&
          (last == null ||
              DateTime.now().difference(last) > const Duration(days: 1))) {
        final byTitle = <String, List<JItem>>{};
        for (final t in await client.allSongs()) {
          (byTitle[_plain(t.name)] ??= []).add(t);
        }
        for (final id in left) {
          final old = entries[id]?.track;
          if (old == null) continue;
          final t = find(old, byTitle[_plain(old.name)] ?? const []);
          if (t != null) {
            moved[id] = t;
            taken.add(t.id);
          }
        }
        _fullSearchAt = DateTime.now();
      }
      final unused = applyMoved(moved, movedPlaylists);
      revision++;
      await _save();
      // Doubles : la même chanson est déjà là sous son nouvel identifiant.
      for (final path in unused) {
        final f = File(path);
        if (await f.exists()) await f.delete();
      }
      _relinked = true;
      notifyListeners();
    } catch (e) {
      debugPrint('Téléchargements à rattacher : $e');
    } finally {
      _relinking = false;
    }
  }

  static String _plain(String? s) => (s ?? '')
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static Set<String> _artistsOf(JItem t) => {
    for (final a in [...t.artists, ?t.albumArtist])
      for (final x in a.split(RegExp(r'[,;/&]'))) _plain(x),
  }..remove('');

  static bool _sameArtist(JItem a, JItem b) =>
      _artistsOf(a).intersection(_artistsOf(b)).isNotEmpty;

  static bool _closeDuration(JItem a, JItem b, int seconds) {
    final x = a.duration, y = b.duration;
    if (x == null || y == null) return false;
    return (x - y).abs() <= Duration(seconds: seconds);
  }

  /// Le morceau de [candidates] qui est la même chanson que [old] (titre,
  /// artiste et durée), ou null. De préférence un morceau qui n'est pas déjà
  /// téléchargé ([have]), puis du même album.
  @visibleForTesting
  static JItem? matchMoved(
    JItem old,
    List<JItem> candidates, [
    Set<String> have = const {},
  ]) {
    final same = [
      for (final t in candidates)
        if (_plain(t.name) == _plain(old.name) &&
            _sameArtist(old, t) &&
            _closeDuration(old, t, 3))
          t,
    ];
    bool album(JItem t) => _plain(t.album) == _plain(old.album);
    final free = same.where((t) => !have.contains(t.id));
    return free.where(album).firstOrNull ??
        free.firstOrNull ??
        same.where(album).firstOrNull ??
        same.firstOrNull;
  }

  /// Remplace les anciens identifiants par les nouveaux ([moved] : morceaux,
  /// [movedPlaylists] : playlists). Renvoie les fichiers devenus inutiles.
  @visibleForTesting
  List<String> applyMoved(
    Map<String, JItem> moved,
    Map<String, JItem> movedPlaylists,
  ) {
    final unused = <String>[];
    moved.forEach((oldId, t) {
      final e = entries.remove(oldId);
      if (e == null) return;
      if (entries.containsKey(t.id)) {
        unused.add(e.file);
        return;
      }
      entries[t.id] = DownloadEntry(
        track: t,
        file: e.file,
        bytes: e.bytes,
        kbps: e.kbps,
      );
      final cover = covers[e.track.imageItemId];
      final img = t.imageItemId;
      if (cover != null && img != null) covers.putIfAbsent(img, () => cover);
    });
    for (final d in playlists.values.toList()) {
      final p = movedPlaylists[d.id];
      final ids = [for (final id in d.trackIds) moved[id]?.id ?? id];
      if (p == null) {
        playlists[d.id] = DownloadedPlaylist(d.id, d.name, ids);
      } else {
        playlists.remove(d.id);
        playlists.putIfAbsent(
          p.id,
          () => DownloadedPlaylist(p.id, p.displayName, ids),
        );
      }
    }
    return unused;
  }

  bool _fillingGenres = false;

  /// Morceaux téléchargés par une ancienne version : leurs genres sont
  /// demandés au serveur (pour l'onglet Genres hors connexion).
  Future<void> fillGenres(JellyfinClient client) async {
    if (_fillingGenres) return;
    final missing = [
      for (final e in entries.values)
        if (e.track.genres == null) e.track.id,
    ];
    if (missing.isEmpty) return;
    _fillingGenres = true;
    var changed = false;
    try {
      for (var i = 0; i < missing.length; i += 100) {
        final batch = missing.sublist(i, (i + 100).clamp(0, missing.length));
        for (final t in await client.itemsByIds(batch)) {
          final e = entries[t.id];
          if (e == null || t.genres == null) continue;
          entries[t.id] = DownloadEntry(
            track: e.track.withGenres(t.genres!),
            file: e.file,
            bytes: e.bytes,
            kbps: e.kbps,
          );
          changed = true;
        }
      }
    } catch (e) {
      debugPrint('Genres des téléchargements : $e');
    } finally {
      _fillingGenres = false;
    }
    if (!changed) return;
    revision++;
    await _save();
    notifyListeners();
  }

  /// Combien des morceaux [ids] (ex. ceux d'une playlist) sont sur le
  /// téléphone : aucun, une partie ou tous.
  OfflineState offlineStateOf(List<String>? ids) {
    if (ids == null || ids.isEmpty || entries.isEmpty) return OfflineState.none;
    final n = ids.where(entries.containsKey).length;
    if (n == 0) return OfflineState.none;
    return n == ids.length ? OfflineState.complete : OfflineState.partial;
  }

  /// En attente dans la file de téléchargement.
  bool isQueued(String trackId) => _queue.any((j) => j.track.id == trackId);

  /// Progression (0 à 1, -1 si inconnue) si ce morceau est en cours de
  /// téléchargement, sinon null.
  double? progressOf(String trackId) =>
      current?.id == trackId ? currentProgress : null;

  /// Fichier local du morceau, s'il est téléchargé.
  String? fileFor(String trackId) => entries[trackId]?.file;

  /// Pochette locale, si elle a été enregistrée avec un téléchargement.
  String? coverFor(String? imageItemId) =>
      imageItemId == null ? null : covers[imageItemId];

  /// Morceaux d'une playlist téléchargée, dans son ordre (seulement ceux
  /// présents sur le téléphone).
  List<JItem> tracksOf(DownloadedPlaylist p) => [
    for (final id in p.trackIds)
      if (entries[id] != null) entries[id]!.track,
  ];

  /// Tous les morceaux téléchargés, triés par titre.
  List<JItem> get allTracks =>
      entries.values.map((e) => e.track).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Place occupée par tous les téléchargements (fichiers et pochettes).
  Future<int> diskUsage() async {
    final dir = _dir;
    if (dir == null || !await dir.exists()) return 0;
    var sum = 0;
    await for (final f in dir.list(recursive: true)) {
      if (f is File) sum += await f.length();
    }
    return sum;
  }

  /// Ajoute des morceaux à télécharger. [kbps] : débit MP3, ou null pour le
  /// fichier original. Avec [playlist], la playlist est aussi gardée pour
  /// l'écoute hors connexion (dans son ordre).
  Future<void> enqueue(List<JItem> tracks, {int? kbps, JItem? playlist}) async {
    if (!supported || _dir == null) return;
    if (playlist != null) {
      playlists[playlist.id] = DownloadedPlaylist(
        playlist.id,
        playlist.displayName,
        [for (final t in tracks) t.id],
      );
      await _save();
    }
    for (final t in tracks) {
      final have = entries[t.id];
      // Déjà là dans la même qualité, ou déjà prévu : rien à faire.
      if (have != null && have.kbps == kbps) continue;
      if (_queue.any((j) => j.track.id == t.id)) continue;
      _queue.add(_Job(t, kbps));
      total++;
    }
    notifyListeners();
    if (_queue.isNotEmpty && !_askedPermission) {
      _askedPermission = true;
      await DownloadNotification.askPermission();
    }
    _run();
  }

  /// Arrête les téléchargements en attente (le morceau en cours est
  /// abandonné).
  void cancel() {
    _cancelled = true;
    _queue.clear();
    notifyListeners();
  }

  bool _skipCurrent = false;
  bool _askedPermission = false;

  // ---- Notification de progression ----

  DateTime _lastNotified = DateTime(0);
  int _lastPermille = -1;

  /// Met à jour la notification (au plus deux fois par seconde, sauf si
  /// [force]).
  void _notify({bool force = false}) {
    if (!_running || total <= 0) return;
    final cur = currentProgress < 0 ? 0.0 : currentProgress;
    final permille = (((done + failed + cur) / total) * 1000).round().clamp(
      0,
      1000,
    );
    final now = DateTime.now();
    if (!force &&
        (permille == _lastPermille ||
            now.difference(_lastNotified) <
                const Duration(milliseconds: 500))) {
      return;
    }
    _lastNotified = now;
    _lastPermille = permille;
    final n = (done + failed + 1).clamp(1, total);
    final name = current?.name;
    DownloadNotification.update(
      title: total == 1
          ? 'Téléchargement de la musique'
          : 'Téléchargement : $n sur $total',
      text: name ?? '',
      progress: permille,
      max: 1000,
    );
  }

  /// Annule le téléchargement d'un seul morceau (en attente ou en cours).
  /// Renvoie faux s'il n'y avait plus rien à annuler (déjà terminé).
  bool cancelTrack(String trackId) {
    final before = _queue.length;
    _queue.removeWhere((j) => j.track.id == trackId);
    var cancelled = before != _queue.length;
    total -= before - _queue.length;
    if (current?.id == trackId) {
      _skipCurrent = true;
      total--;
      cancelled = true;
    }
    notifyListeners();
    return cancelled;
  }

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    _cancelled = false;
    await DownloadNotification.clearDone();
    while (_queue.isNotEmpty && !_cancelled) {
      final job = _queue.removeAt(0);
      current = job.track;
      currentProgress = 0;
      _skipCurrent = false;
      notifyListeners();
      _notify(force: true);
      try {
        await _download(job);
        done++;
      } catch (e) {
        if (!_cancelled && !_skipCurrent) failed++;
        debugPrint('Téléchargement échoué (${job.track.name}) : $e');
      }
    }
    current = null;
    _running = false;
    await DownloadNotification.stop();
    // Résumé silencieux (utile si l'application est en arrière-plan).
    if (!_cancelled && (done > 0 || failed > 0)) {
      await DownloadNotification.done(
        failed == 0
            ? 'Téléchargements terminés'
            : 'Téléchargements terminés, avec des erreurs',
        [
          done == 1 ? '1 morceau téléchargé' : '$done morceaux téléchargés',
          if (failed > 0) failed == 1 ? '1 échec' : '$failed échecs',
        ].join(' · '),
      );
    }
    // Compteurs remis à zéro pour la prochaine série.
    total = done = failed = 0;
    revision++;
    notifyListeners();
  }

  Future<void> _download(_Job job) async {
    final c = session.client;
    final dir = _dir;
    if (c == null || dir == null) throw StateError('Non connecté');
    final t = job.track;
    final req = http.Request(
      'GET',
      Uri.parse(c.streamUrl(t.id, maxKbps: job.kbps)),
    )..headers.addAll(c.streamHeaders);
    final res = await _http.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode >= 400) throw HttpException('Erreur ${res.statusCode}');
    final ext = _extension(res.headers['content-type'], job.kbps);
    final part = File('${dir.path}/${t.id}.part');
    final sink = part.openWrite();
    // Taille attendue : annoncée par le serveur, sinon estimée (conversion
    // MP3 en direct : la taille n'est pas connue d'avance).
    final expected =
        res.contentLength ??
        (job.kbps != null && t.duration != null
            ? t.duration!.inSeconds * job.kbps! * 1000 ~/ 8
            : null);
    var received = 0;
    try {
      await for (final chunk in res.stream) {
        if (_cancelled || _skipCurrent) throw StateError('Annulé');
        sink.add(chunk);
        received += chunk.length;
        currentProgress = expected == null || expected == 0
            ? -1
            : (received / expected).clamp(0.0, 1.0);
        notifyListeners();
        _notify();
      }
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await part.exists()) await part.delete();
      rethrow;
    }
    // Remplace une éventuelle version précédente (autre qualité).
    final old = entries[t.id];
    if (old != null && old.file != '${dir.path}/${t.id}.$ext') {
      final f = File(old.file);
      if (await f.exists()) await f.delete();
    }
    final file = await part.rename('${dir.path}/${t.id}.$ext');
    entries[t.id] = DownloadEntry(
      track: t,
      file: file.path,
      bytes: received,
      kbps: job.kbps,
    );
    await _saveCover(t);
    revision++;
    await _save();
    notifyListeners();
  }

  static String _extension(String? contentType, int? kbps) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('flac')) return 'flac';
    if (ct.contains('mpeg') || ct.contains('mp3')) return 'mp3';
    if (ct.contains('ogg') || ct.contains('opus')) return 'ogg';
    if (ct.contains('mp4') || ct.contains('m4a') || ct.contains('aac')) {
      return 'm4a';
    }
    if (ct.contains('wav')) return 'wav';
    return kbps == null ? 'audio' : 'mp3';
  }

  /// Garde la pochette pour l'affichage hors connexion (une par album).
  Future<void> _saveCover(JItem t) async {
    final img = t.imageItemId;
    final c = session.client;
    final dir = _dir;
    if (img == null || c == null || dir == null || covers.containsKey(img)) {
      return;
    }
    try {
      final url = c.imageUrl(img, maxWidth: 400);
      if (url == null) return;
      final res = await _http
          .get(Uri.parse(url), headers: c.streamHeaders)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return;
      final f = File('${dir.path}/covers/$img.jpg');
      await f.writeAsBytes(res.bodyBytes);
      covers[img] = f.path;
    } catch (_) {
      // Pas de pochette : l'icône de secours sera affichée.
    }
  }

  /// Supprime le téléchargement d'un morceau.
  Future<void> remove(String trackId) async {
    final e = entries.remove(trackId);
    if (e != null) {
      final f = File(e.file);
      if (await f.exists()) await f.delete();
    }
    await _cleanup();
  }

  /// Supprime une playlist téléchargée et ses morceaux (sauf ceux qui font
  /// aussi partie d'une autre playlist téléchargée).
  Future<void> removePlaylist(String playlistId) async {
    final p = playlists.remove(playlistId);
    if (p != null) {
      final keep = {for (final o in playlists.values) ...o.trackIds};
      for (final id in p.trackIds) {
        if (keep.contains(id)) continue;
        final e = entries.remove(id);
        if (e != null) {
          final f = File(e.file);
          if (await f.exists()) await f.delete();
        }
      }
    }
    await _cleanup();
  }

  /// Supprime tous les téléchargements.
  Future<void> clearAll() async {
    cancel();
    entries.clear();
    playlists.clear();
    covers.clear();
    final dir = _dir;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
      await Directory('${dir.path}/covers').create(recursive: true);
    }
    revision++;
    await _save();
    notifyListeners();
  }

  /// Retire les pochettes qui ne servent plus et enregistre l'index.
  Future<void> _cleanup() async {
    final used = {for (final e in entries.values) e.track.imageItemId};
    for (final img in covers.keys.toList()) {
      if (used.contains(img)) continue;
      final path = covers.remove(img)!;
      if (covers.containsValue(path)) continue; // sert à un autre album
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
    revision++;
    await _save();
    notifyListeners();
  }

  @override
  void dispose() {
    _http.close();
    super.dispose();
  }
}

/// Taille lisible : « 12,3 Mo », « 1,2 Go ».
String formatBytes(num bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} Ko';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} Mo';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2).replaceAll('.', ',')} Go';
}
