import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../device.dart';
import '../state/app_exit.dart';

/// Lu une seule fois : sur Linux, le dossier est renommé pendant une mise à
/// jour.
final String _appDir = File(Platform.resolvedExecutable).parent.path;
final String _sep = Platform.pathSeparator;

/// Télécharge la nouvelle version ([url]), la vérifie, remplace les fichiers
/// de l'application et la relance. En cas de problème, lance une exception :
/// l'application continue alors normalement.
Future<void> installDesktopUpdate(
  String url, {
  required String? sha256Hex,
  required bool Function() cancelled,
  required void Function(double) onProgress,
}) async {
  await _checkWritable();
  final work = await Directory.systemTemp.createTemp('JellyMusic-maj');
  try {
    // 1. Téléchargement et vérification.
    final pack = File('${work.path}${_sep}paquet');
    final client = http.Client();
    try {
      final res = await client.send(http.Request('GET', Uri.parse(url)));
      if (res.statusCode != 200) {
        throw Exception('Téléchargement refusé (code ${res.statusCode}).');
      }
      final total = res.contentLength ?? 0;
      final sink = pack.openWrite();
      var received = 0;
      try {
        await for (final chunk in res.stream) {
          if (cancelled()) return;
          sink.add(chunk);
          received += chunk.length;
          if (total > 0 && received < total) onProgress(received / total);
        }
      } finally {
        await sink.close();
      }
    } finally {
      client.close();
    }
    final sum = await sha256.bind(pack.openRead()).first;
    if (sha256Hex != null && '$sum' != sha256Hex) {
      throw Exception('Le fichier téléchargé est abîmé. Réessayez.');
    }
    if (cancelled()) return;
    onProgress(1);

    // 2. Ouverture du paquet, puis remplacement. « tar » lit aussi les .zip
    // sous Windows 10 et 11.
    final fresh = Directory(
      Platform.isLinux ? '$_appDir.new' : '${work.path}${_sep}nouveau',
    );
    if (await fresh.exists()) await fresh.delete(recursive: true);
    await fresh.create();
    final tar = Platform.isWindows
        ? '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}'
              r'\System32\tar.exe'
        : 'tar';
    final r = await Process.run(tar, [
      '-xf',
      pack.path,
      '-C',
      fresh.path,
      '--strip-components=1',
    ]);
    final exe = Platform.isWindows ? 'JellyMusic.exe' : 'jellymusic';
    if (r.exitCode != 0 || !await File('${fresh.path}$_sep$exe').exists()) {
      throw Exception('Le fichier téléchargé ne contient pas JellyMusic.');
    }
    if (Platform.isWindows) {
      await _replaceOnWindows(fresh);
    } else {
      await _replaceOnLinux(fresh);
    }
    // 3. Relance. La nouvelle version attend la fin de celle-ci (une seule
    // fenêtre JellyMusic à la fois).
    if (Platform.isWindows) {
      await Process.start(
        '$_appDir$_sep$exe',
        const ['--apres-mise-a-jour'],
        workingDirectory: _appDir,
        mode: ProcessStartMode.detached,
      );
    } else {
      await Process.start(
        'sh',
        [
          '-c',
          'while kill -0 "\$1" 2>/dev/null; do sleep 0.2; done; exec "\$2"',
          'sh',
          '$pid',
          '$_appDir/$exe',
        ],
        workingDirectory: _appDir,
        mode: ProcessStartMode.detached,
      );
    }
  } finally {
    try {
      await work.delete(recursive: true);
    } catch (_) {}
  }
  await AppExit.quit();
}

Future<void> _checkWritable() async {
  final f = File('$_appDir$_sep.jellymusic-test');
  try {
    await f.writeAsString('ok');
    await f.delete();
  } catch (_) {
    throw Exception(
      'Le dossier de JellyMusic ne peut pas être modifié. Téléchargez la '
      'nouvelle version sur la page GitHub de JellyMusic.',
    );
  }
}

/// Windows interdit d'effacer un fichier utilisé (JellyMusic.exe, les .dll)
/// mais permet de le renommer : l'ancien devient « .old » (effacé au prochain
/// lancement) et le nouveau prend sa place.
Future<void> _replaceOnWindows(Directory fresh) async {
  final moved = <(File, File)>[]; // (place d'origine, ancien fichier)
  final added = <File>[];
  try {
    await for (final e in fresh.list(recursive: true)) {
      if (e is! File) continue;
      final target = File('$_appDir${e.path.substring(fresh.path.length)}');
      await target.parent.create(recursive: true);
      if (await target.exists()) {
        final old = await _freeOldName(target);
        await target.rename(old.path);
        moved.add((target, old));
      } else {
        added.add(target);
      }
      await e.copy(target.path);
    }
  } catch (_) {
    // Échec en route : l'ancienne version est remise au complet.
    for (final f in added) {
      if (await f.exists()) await f.delete();
    }
    for (final (target, old) in moved) {
      if (await target.exists()) await target.delete();
      await old.rename(target.path);
    }
    rethrow;
  }
}

Future<File> _freeOldName(File f) async {
  for (var i = 0; i < 20; i++) {
    final old = File('${f.path}.$i.old');
    if (!await old.exists()) return old;
    try {
      await old.delete();
      return old;
    } catch (_) {}
  }
  throw Exception('Impossible de remplacer ${f.uri.pathSegments.last}.');
}

/// La nouvelle version, préparée au complet à côté, prend la place du
/// dossier.
Future<void> _replaceOnLinux(Directory fresh) async {
  final old = Directory('$_appDir.old');
  if (await old.exists()) await old.delete(recursive: true);
  await Directory(_appDir).rename(old.path);
  try {
    await fresh.rename(_appDir);
  } catch (_) {
    await old.rename(_appDir);
    rethrow;
  }
}

/// Au lancement : efface les anciens fichiers laissés par une mise à jour.
Future<void> cleanUpOldFiles() async {
  if (!isDesktop) return;
  try {
    if (Platform.isLinux) {
      final old = Directory('$_appDir.old');
      if (await old.exists()) await old.delete(recursive: true);
      return;
    }
    await for (final e in Directory(_appDir).list(recursive: true)) {
      if (e is File && RegExp(r'\.\d+\.old$').hasMatch(e.path)) {
        try {
          await e.delete();
        } catch (_) {}
      }
    }
  } catch (_) {}
}
