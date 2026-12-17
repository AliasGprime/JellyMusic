import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../state/local_music.dart';
import 'library_tabs.dart';
import 'offline_library.dart';
import 'widgets.dart';

/// Bibliothèque > Local (Android) : chansons du dossier Musique du
/// téléphone, classées par artistes, albums et chansons, à part de la
/// musique du serveur.
class LocalPage extends StatefulWidget {
  const LocalPage({super.key});

  @override
  State<LocalPage> createState() => _LocalPageState();
}

class _LocalPageState extends State<LocalPage> {
  final _lm = LocalMusic.instance;
  DateTime _scanned = DateTime.now();

  @override
  void initState() {
    super.initState();
    _lm.ensureLoaded();
  }

  /// Tirer la liste vers le bas : nouvelle lecture du dossier Musique (au
  /// plus une fois toutes les 10 s).
  Future<List<JItem>> _tracks(int start) async {
    if (start == 0 &&
        DateTime.now().difference(_scanned) > const Duration(seconds: 10)) {
      _scanned = DateTime.now();
      await _lm.refresh();
    }
    return _lm.tracks ?? const [];
  }

  @override
  Widget build(BuildContext context) {
    final lm = context.watch<LocalMusic>();
    final tracks = lm.tracks;
    if (lm.permission == false) return _askPermission(context);
    if (tracks == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (tracks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.phone_android, size: 56),
              const SizedBox(height: 12),
              const Text(
                'Aucune chanson dans le dossier Musique du téléphone.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: lm.loading ? null : lm.refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('Actualiser'),
              ),
            ],
          ),
        ),
      );
    }
    OfflineLibrary lib() => OfflineLibrary.of(_lm.tracks ?? const []);
    // Refaite quand la liste change (nouvelle lecture du dossier).
    return KeyedSubtree(
      key: ObjectKey(tracks),
      child: SegmentedPages(
        labels: const ['Artistes', 'Albums', 'Chansons'],
        icons: const [Icons.person, Icons.album, Icons.music_note],
        children: [
          PagedItems(
            alphabet: true,
            fetch: (s, l, letter) async {
              await _tracks(s);
              return OfflineLibrary.page(lib().artists, s, l, letter);
            },
            emptyText: 'Aucun artiste.',
            itemBuilder: (context, items, i) {
              final a = items[i];
              return ListTile(
                leading: const CoverImage(
                  itemId: null,
                  radius: 24,
                  fallback: Icons.person,
                ),
                title: Text(a.name),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => OfflineTracksScreen(
                      title: a.name,
                      tracks: lib().tracksOfArtist(a.name),
                      addToPlaylist: true,
                    ),
                  ),
                ),
              );
            },
          ),
          PagedItems(
            grid: true,
            alphabet: true,
            fetch: (s, l, letter) async {
              await _tracks(s);
              return OfflineLibrary.page(lib().albums, s, l, letter);
            },
            emptyText: 'Aucun album.',
            itemBuilder: (context, items, i) {
              final a = items[i];
              return AlbumCard(
                album: a,
                coverId: lib().coverOfAlbum(a.id),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => OfflineTracksScreen(
                      title: a.name,
                      tracks: lib().tracksOfAlbum(a.id),
                      album: true,
                      addToPlaylist: true,
                    ),
                  ),
                ),
              );
            },
          ),
          PagedItems(
            alphabet: true,
            fetch: (s, l, letter) async =>
                OfflineLibrary.page(await _tracks(s), s, l, letter),
            headerFor: (letter) => PlayButtons(
              key: ValueKey(letter),
              loadTracks: () async => (_lm.tracks ?? const <JItem>[])
                  .where((t) => OfflineLibrary.startsWith(t.name, letter))
                  .toList(),
            ),
            emptyText: 'Aucune chanson.',
            itemBuilder: (context, items, i) =>
                TrackTile(tracks: items, index: i),
          ),
        ],
      ),
    );
  }

  Widget _askPermission(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.phone_android, size: 56),
            const SizedBox(height: 12),
            const Text(
              'Pour afficher les chansons du dossier Musique du téléphone, '
              'JellyMusic a besoin d\'accéder à votre musique.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final ok = await _lm.requestPermission();
                if (!ok) {
                  messenger.showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Accès refusé. Vous pouvez l\'autoriser dans les '
                        'paramètres Android de l\'application (Autorisations '
                        '> Musique et audio).',
                      ),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.lock_open),
              label: const Text('Autoriser l\'accès à la musique'),
            ),
          ],
        ),
      ),
    );
  }
}

/// « Voir l'album » d'une chanson du téléphone.
void openLocalAlbum(BuildContext context, JItem track) {
  final lib = OfflineLibrary.of(LocalMusic.instance.tracks ?? const []);
  final key = OfflineLibrary.albumKey(track);
  final tracks = lib.tracksOfAlbum(key);
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => OfflineTracksScreen(
        title: (track.album ?? '').isEmpty ? 'Album inconnu' : track.album!,
        tracks: tracks.isEmpty ? [track] : tracks,
        album: true,
        addToPlaylist: true,
      ),
    ),
  );
}
