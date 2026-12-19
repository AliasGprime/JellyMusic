import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../state/download_store.dart';
import '../state/local_music.dart';
import '../state/playlist_store.dart';
import '../state/session.dart';
import 'widgets.dart';

String _countLabel(int n) => n == 1 ? '1 morceau' : '$n morceaux';

/// Explication pour les chansons du téléphone ajoutées à une playlist.
const _phoneNote =
    'Les chansons du téléphone ne sont pas envoyées au serveur : elles '
    'apparaissent dans la playlist sur cet appareil seulement, marquées '
    '« Locale ».';

/// Demande un nom de playlist (création ou renommage).
Future<String?> askPlaylistName(
  BuildContext context, {
  String title = 'Nouvelle playlist',
  String action = 'Créer',
  String initial = '',
}) {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) {
      void submit() {
        final v = ctrl.text.trim();
        if (v.isNotEmpty) Navigator.of(context).pop(v);
      }

      return AlertDialog(
        scrollable: true,
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Nom de la playlist'),
          onSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Annuler'),
          ),
          FilledButton(onPressed: submit, child: Text(action)),
        ],
      );
    },
  );
}

/// Nom d'une nouvelle playlist et son statut (privée ou publique).
typedef NewPlaylist = ({String name, bool private});

/// Demande le nom d'une nouvelle playlist, avec la case « Privée » (cochée
/// par défaut). [note] : petite explication sous le nom.
Future<NewPlaylist?> askNewPlaylist(
  BuildContext context, {
  String title = 'Nouvelle playlist',
  String action = 'Créer',
  String initial = '',
  bool private = true,
  String? note,
}) {
  final ctrl = TextEditingController(text: initial);
  var isPrivate = private;
  return showDialog<NewPlaylist>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void submit() {
          final v = ctrl.text.trim();
          if (v.isNotEmpty) {
            Navigator.of(context).pop((name: v, private: isPrivate));
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Nom de la playlist',
                ),
                onSubmitted: (_) => submit(),
              ),
              if (note != null) ...[
                const SizedBox(height: 8),
                Text(note, style: Theme.of(context).textTheme.bodySmall),
              ],
              ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: isPrivate,
                  onChanged: (v) => setState(() => isPrivate = v ?? true),
                  title: const Text('Privée'),
                  subtitle: Text(
                    isPrivate
                        ? 'Visible seulement par votre compte.'
                        : 'Visible par tous les comptes.',
                  ),
                  secondary: Icon(
                    isPrivate ? Icons.person_outline : Icons.group_outlined,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Annuler'),
            ),
            FilledButton(onPressed: submit, child: Text(action)),
          ],
        );
      },
    ),
  );
}

String _normalize(String s) => s.trim().toLowerCase();

/// Cherche, parmi les playlists que ce compte voit, une playlist portant déjà
/// ce nom (casse ignorée), y compris celles cachées dans l'application (vides
/// ou ne contenant que des vidéos). Les playlists privées des autres comptes
/// ne comptent pas : chacun peut avoir sa « Rock ».
Future<JItem?> findPlaylistByName(
  PlaylistStore store,
  String name, {
  String? excludeId,
}) async {
  await store.refresh(); // liste fraîche : quelqu'un a pu en créer ailleurs
  final n = _normalize(name);
  return store.mine
      ?.where((p) => p.id != excludeId && _normalize(p.displayName) == n)
      .firstOrNull;
}

/// Décrit une playlist existante pour la boîte d'avertissement.
String describeExisting(JItem p) {
  final music = p.musicCount ?? 0;
  final other = (p.childCount ?? 0) - music;
  if (music > 0) {
    return 'Elle contient ${_countLabel(music)}'
        '${other > 0 ? ' et $other autre(s) élément(s) (vidéos)' : ''}.';
  }
  if (other > 0) {
    return 'Elle ne contient que des vidéos ($other élément(s)) : c\'est pour '
        'ça qu\'elle n\'apparaît pas dans l\'application.';
  }
  return 'Elle est vide : c\'est pour ça qu\'elle n\'apparaît pas encore dans '
      'l\'onglet Playlists.';
}

enum _DuplicateChoice { useExisting, createAnyway, rename }

/// Crée une playlist vide (ou remplie de [tracks]) après avoir demandé son nom.
/// Si le nom existe déjà, propose d'utiliser l'existante, de créer quand même
/// ou de changer le nom. Renvoie l'id de la playlist utilisée.
Future<String?> createPlaylistFlow(
  BuildContext context, {
  List<JItem> tracks = const [],
}) async {
  final store = context.read<PlaylistStore>();
  final messenger = ScaffoldMessenger.of(context);
  if (context.read<Session>().offline) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Hors connexion : une nouvelle playlist se crée sur le serveur, '
          'il faut la connexion.',
        ),
      ),
    );
    return null;
  }
  final phone = tracks.any((t) => LocalMusic.isLocal(t.id));
  var initial = '';
  var private = true;
  String name;
  while (true) {
    final asked = await askNewPlaylist(
      context,
      initial: initial,
      private: private,
      note: phone ? _phoneNote : null,
    );
    if (asked == null || !context.mounted) return null;
    name = asked.name;
    private = asked.private;

    final JItem? existing;
    try {
      existing = await findPlaylistByName(store, name);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
      return null;
    }
    if (existing == null || !context.mounted) break;

    final choice = await showDialog<_DuplicateChoice>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('« ${existing!.displayName} » existe déjà'),
        content: Text(
          '${describeExisting(existing)}\n\n'
          'Créer une nouvelle playlist donnerait deux playlists portant le '
          'même nom sur votre serveur.',
        ),
        actionsOverflowDirection: VerticalDirection.down,
        actionsOverflowButtonSpacing: 4,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(_DuplicateChoice.rename),
            child: const Text('Changer le nom'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(_DuplicateChoice.createAnyway),
            child: const Text('Créer quand même'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(_DuplicateChoice.useExisting),
            child: Text(
              tracks.isEmpty ? 'Ouvrir l\'existante' : 'Ajouter à l\'existante',
            ),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return null;
    if (choice == _DuplicateChoice.rename) {
      initial = name;
      continue;
    }
    if (choice == _DuplicateChoice.createAnyway) break;

    // Utiliser la playlist existante.
    if (tracks.isNotEmpty) {
      try {
        await store.add(existing.id, tracks);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '${_countLabel(tracks.length)} ajouté(s) à « ${existing.displayName} »',
            ),
          ),
        );
      } catch (e) {
        messenger.showSnackBar(
          SnackBar(content: Text('Ajout impossible : $e')),
        );
        return null;
      }
    }
    return existing.id;
  }

  try {
    final id = await store.create(name, tracks: tracks, private: private);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          tracks.isEmpty
              ? 'Playlist « $name » créée'
              : '${_countLabel(tracks.length)} dans la nouvelle playlist « $name »',
        ),
      ),
    );
    return id;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Création impossible : $e')));
    return null;
  }
}

/// Feuille « Ajouter à une playlist » : choisir une playlist ou en créer une.
/// [loadTracks] permet de charger les morceaux (ex. un album) au moment du choix.
Future<void> showAddToPlaylist(
  BuildContext context, {
  List<JItem>? tracks,
  Future<List<JItem>> Function()? loadTracks,
}) async {
  assert(tracks != null || loadTracks != null);
  final store = context.read<PlaylistStore>();
  final messenger = ScaffoldMessenger.of(context);
  final offline = context.read<Session>().offline;
  // Hors connexion, seules les chansons du téléphone peuvent être ajoutées
  // (elles restent sur cet appareil) : rien n'est envoyé au serveur.
  final phoneOnly =
      tracks != null &&
      tracks.isNotEmpty &&
      tracks.every((t) => LocalMusic.isLocal(t.id));
  if (offline && !phoneOnly) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Hors connexion : seules les chansons du téléphone peuvent être '
          'ajoutées à une playlist.',
        ),
      ),
    );
    return;
  }
  if (offline) {
    if (store.playlists == null) store.refresh(); // copie sur le téléphone
  } else {
    store.ensureLoaded();
  }
  final phone = (tracks ?? const []).any((t) => LocalMusic.isLocal(t.id));

  final choice = await showModalBottomSheet<_Choice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _PickerSheet(phone: phone, offline: offline),
  );
  if (choice == null || !context.mounted) return;

  List<JItem> list;
  try {
    list = tracks ?? await loadTracks!();
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('$e')));
    return;
  }
  if (list.isEmpty || !context.mounted) return;

  if (choice.playlist == null) {
    await createPlaylistFlow(context, tracks: list);
    return;
  }
  final p = choice.playlist!;
  try {
    await store.add(p.id, list);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${_countLabel(list.length)} ajouté(s) à « ${p.displayName} »',
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Ajout impossible : $e')));
  }
}

/// Petits symboles à droite d'une playlist : cadenas pour une playlist
/// Spotify verrouillée, silhouette pour une playlist privée (rien si
/// publique), et sur téléphone, ses morceaux téléchargés (en partie ou tous).
class PlaylistBadge extends StatelessWidget {
  final JItem playlist;
  const PlaylistBadge({super.key, required this.playlist});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, tip) = PlaylistStore.isLocalPlaylist(playlist.id)
        ? (Icons.phone_android, 'Playlist locale : sur ce téléphone seulement')
        : playlist.isLocked
        ? (Icons.lock_outline, 'Playlist Spotify verrouillée')
        : playlist.isPrivate
        ? (Icons.person_outline, 'Privée : visible seulement par vous')
        : (null, '');
    final offline = context.select<DownloadStore, OfflineState>(
      // Chansons du téléphone : pas concernées par les téléchargements.
      (d) => d.offlineStateOf(
        playlist.musicIds?.where((id) => !LocalMusic.isLocal(id)).toList(),
      ),
    );
    final (dlIcon, dlTip, dlColor) = switch (offline) {
      OfflineState.none => (null, '', null),
      OfflineState.partial => (
        Icons.download_for_offline_outlined,
        'Téléchargée en partie',
        scheme.onSurfaceVariant,
      ),
      OfflineState.complete => (
        Icons.download_for_offline,
        'Entièrement téléchargée',
        scheme.primary,
      ),
    };
    if (icon == null && dlIcon == null) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dlIcon != null)
          Tooltip(
            message: dlTip,
            child: Icon(dlIcon, size: 20, color: dlColor),
          ),
        if (icon != null && dlIcon != null) const SizedBox(width: 6),
        if (icon != null)
          Tooltip(
            message: tip,
            child: Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _Choice {
  final JItem? playlist; // null = nouvelle playlist
  const _Choice(this.playlist);
}

class _PickerSheet extends StatelessWidget {
  /// Des chansons du téléphone sont ajoutées (petite explication).
  final bool phone;

  /// Hors connexion : pas de nouvelle playlist (elle se crée sur le serveur).
  final bool offline;
  const _PickerSheet({required this.phone, required this.offline});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PlaylistStore>();
    final local = store.local;
    final server = store.pickable ?? const <JItem>[];
    final playlists = [...local, ...server];
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView(
        controller: scroll,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Ajouter à une playlist',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (!offline)
            ListTile(
              leading: CircleAvatar(
                backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                child: const Icon(Icons.add),
              ),
              title: const Text('Nouvelle playlist…'),
              onTap: () => Navigator.of(context).pop(const _Choice(null)),
            ),
          if (phone)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(
                _phoneNote,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const Divider(),
          if (store.loading && store.playlists == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (store.error != null &&
              store.playlists == null &&
              local.isEmpty)
            ErrorRetry(error: store.error!, onRetry: store.refresh)
          else if (playlists.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('Aucune playlist pour l\'instant.')),
            ),
          for (final p in playlists)
            ListTile(
              leading: CoverImage(
                itemId: p.imageItemId,
                fallback: Icons.queue_music,
              ),
              title: Text(p.displayName),
              subtitle: p.musicCount != null
                  ? Text(_countLabel(p.musicCount!))
                  : null,
              trailing: PlaylistBadge(playlist: p),
              onTap: () => Navigator.of(context).pop(_Choice(p)),
            ),
        ],
      ),
    );
  }
}
