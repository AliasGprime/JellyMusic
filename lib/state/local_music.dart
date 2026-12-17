import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models.dart';

/// Musique du téléphone (onglet Local, Android) : chansons du dossier
/// Musique de la mémoire interne et de la carte SD, à part de la
/// bibliothèque Jellyfin.
///
/// Une chanson du téléphone est un [JItem] dont l'identifiant commence par
/// « local: » ; son album, par « localalbum: » (sert aussi à sa pochette).
class LocalMusic extends ChangeNotifier {
  LocalMusic._();

  /// Une seule copie : le lecteur s'en sert aussi (adresse et pochette).
  static final instance = LocalMusic._();

  static const _channel = MethodChannel('app.jellymusic/local');

  static const _songPrefix = 'local:';
  static const _albumPrefix = 'localalbum:';

  /// Vrai sur Android seulement.
  static bool get supported => !kIsWeb && Platform.isAndroid;

  static bool isLocal(String? id) => id != null && id.startsWith(_songPrefix);

  static bool isLocalAlbum(String? id) =>
      id != null && id.startsWith(_albumPrefix);

  /// Adresse Android de la chanson (lue directement par le lecteur).
  static String uriOf(String id) =>
      'content://media/external/audio/media/${id.substring(_songPrefix.length)}';

  /// null : pas encore vérifié.
  bool? permission;

  /// Chansons du téléphone, par titre ; null : pas encore chargées.
  List<JItem>? tracks;
  bool loading = false;

  /// Album → une de ses chansons (pour extraire la pochette).
  final Map<String, int> _coverSong = {};

  /// Pochettes déjà extraites (album → fichier, null : aucune).
  final Map<String, String?> _covers = {};
  final Map<String, Future<String?>> _coverJobs = {};

  /// Charge la liste (au premier affichage de l'onglet Local).
  Future<void> ensureLoaded() async {
    if (tracks == null && !loading) await refresh();
  }

  Future<void> refresh() async {
    if (!supported) return;
    loading = true;
    notifyListeners();
    try {
      permission = await _channel.invokeMethod<bool>('hasPermission') ?? false;
      if (permission!) {
        final raw = await _channel.invokeListMethod<Map>('songs');
        tracks = raw == null ? tracks : _parse(raw);
      }
    } catch (_) {
      tracks ??= const [];
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Demande l'accès à la musique du téléphone, puis charge la liste.
  Future<bool> requestPermission() async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('requestPermission') ?? false;
    permission = ok;
    notifyListeners();
    if (ok) await refresh();
    return ok;
  }

  List<JItem> _parse(List<Map> raw) {
    _coverSong.clear();
    final out = <JItem>[];
    for (final m in raw) {
      final id = (m['id'] as num).toInt();
      final albumId = (m['albumId'] as num?)?.toInt();
      final albumKey = albumId == null ? null : '$_albumPrefix$albumId';
      if (albumKey != null) _coverSong.putIfAbsent(albumKey, () => id);
      final artist = _clean(m['artist'] as String?);
      final track = (m['track'] as num?)?.toInt();
      final year = (m['year'] as num?)?.toInt();
      final ms = (m['duration'] as num?)?.toInt();
      final genre = _clean(m['genre'] as String?);
      out.add(
        JItem(
          id: '$_songPrefix$id',
          name: _clean(m['title'] as String?) ?? 'Sans titre',
          type: 'Audio',
          albumId: albumKey,
          album: _clean(m['album'] as String?),
          albumArtist: _clean(m['albumArtist'] as String?) ?? artist,
          artists: [?artist],
          // Android : disque × 1000 + piste.
          indexNumber: track == null || track <= 0 ? null : track % 1000,
          discNumber: track == null || track < 1000 ? null : track ~/ 1000,
          productionYear: year == null || year <= 0 ? null : year,
          duration: ms == null || ms <= 0 ? null : Duration(milliseconds: ms),
          // Pochette : celle de l'album (voir [coverFor]).
          albumPrimaryImageTag: albumKey == null ? null : 'local',
          genres: genre == null ? null : [genre],
        ),
      );
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  static String? _clean(String? s) {
    final t = s?.trim();
    if (t == null || t.isEmpty || t == '<unknown>') return null;
    return t;
  }

  /// Pochette déjà extraite de l'album [albumKey] (fichier), sinon null.
  String? coverFor(String? albumKey) => _covers[albumKey];

  /// Extrait (une seule fois) la pochette de l'album [albumKey].
  Future<String?> loadCover(String albumKey) {
    if (_covers.containsKey(albumKey)) {
      return Future.value(_covers[albumKey]);
    }
    return _coverJobs[albumKey] ??= () async {
      if (!_coverSong.containsKey(albumKey)) await ensureLoaded();
      final song = _coverSong[albumKey];
      if (song == null) {
        // Liste pas encore lue (ex. accès refusé) : on réessaiera.
        _coverJobs.remove(albumKey);
        return null;
      }
      String? path;
      {
        try {
          path = await _channel.invokeMethod<String>('cover', {
            'songId': song,
            'albumId': int.parse(albumKey.substring(_albumPrefix.length)),
          });
        } catch (_) {}
      }
      _covers[albumKey] = path;
      _coverJobs.remove(albumKey);
      return path;
    }();
  }
}
