// Moteur audio de Windows et Linux, avec le vrai mpv (sortie muette).
// Ignoré si libmpv est introuvable. Sous Windows, ajouter au PATH :
// build\windows\x64\runner\Release
@TestOn('windows || linux')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellymusic/audio/desktop_audio_native.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

bool _hasMpv() {
  try {
    DynamicLibrary.open(Platform.isWindows ? 'libmpv-2.dll' : 'libmpv.so.2');
    return true;
  } catch (_) {
    return false;
  }
}

/// Silence de [ms] millisecondes (WAV 8 kHz, 16 bits, mono).
Uint8List _wav(int ms) {
  const rate = 8000;
  final size = rate * 2 * ms ~/ 1000;
  final b = ByteData(44 + size);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  b.setUint32(4, 36 + size, Endian.little);
  text(8, 'WAVEfmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  text(36, 'data');
  b.setUint32(40, size, Endian.little);
  return b.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _hasMpv() ? null : 'libmpv introuvable';
  late Directory dir;
  late AudioPlayer player;

  setUpAll(() async {
    HttpOverrides.global = null; // vrai réseau (serveur local du test)
    desktopTestOptions = {'ao': 'null'};
    // Accents et espaces : comme de vrais noms de fichiers.
    dir = await Directory.systemTemp.createTemp('JellyMusic é ');
    if (skip == null) JustAudioPlatform.instance = createDesktopAudio();
  });
  tearDownAll(() => dir.delete(recursive: true));
  setUp(() {
    player = AudioPlayer(
      useProxyForRequestHeaders: false,
      handleInterruptions: false,
      handleAudioSessionActivation: false,
    );
  });
  tearDown(() => player.dispose());

  AudioSource file(int n, int ms) {
    final f = File('${dir.path}/$n #é $ms.wav');
    if (!f.existsSync()) f.writeAsBytesSync(_wav(ms));
    return AudioSource.uri(Uri.file(f.path), tag: n);
  }

  Future<void> until(bool Function() ok, String what) async {
    final sw = Stopwatch()..start();
    while (!ok()) {
      if (sw.elapsed > const Duration(seconds: 8)) {
        fail(
          '$what : index ${player.currentIndex}, ${player.position}, '
          '${player.processingState}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Morceaux joués, dans l'ordre.
  List<int?> record() {
    final seen = <int?>[];
    final sub = player.currentIndexStream.distinct().listen(seen.add);
    addTearDown(sub.cancel);
    return seen;
  }

  test('enchaîne la file puis se termine', () async {
    final d = await player.setAudioSources([
      for (var i = 0; i < 3; i++) file(i, 700),
    ]);
    expect(d!.inMilliseconds, closeTo(700, 30));
    final seen = record();
    unawaited(player.play());
    await until(
      () => player.processingState == ProcessingState.completed,
      'fin',
    );
    expect(seen, [0, 1, 2]);
  }, skip: skip);

  test('aléatoire : joue l\'ordre affiché, en boucle', () async {
    await player.setShuffleModeEnabled(true);
    await player.setLoopMode(LoopMode.all);
    await player.setAudioSources([
      for (var i = 0; i < 5; i++) file(i, 400),
    ], initialIndex: 3);
    final order = List.of(player.effectiveIndices);
    expect(order.first, 3);
    final seen = record();
    unawaited(player.play());
    await until(() => seen.length >= 7, 'boucle');
    expect(seen.take(7), [...order, order[0], order[1]]);
    // Nouveau mélange en pleine lecture.
    await player.shuffle();
    final now = player.currentIndex!;
    final next =
        player.effectiveIndices[(player.effectiveIndices.indexOf(now) + 1) % 5];
    await until(() => player.currentIndex != now, 'suivant');
    expect(player.currentIndex, next);
  }, skip: skip);

  test('répéter un morceau', () async {
    await player.setLoopMode(LoopMode.one);
    await player.setAudioSources([file(0, 400), file(1, 400)]);
    unawaited(player.play());
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(player.currentIndex, 0);
    expect(player.processingState, ProcessingState.ready);
    await player.setLoopMode(LoopMode.off);
    await until(() => player.currentIndex == 1, 'suite');
  }, skip: skip);

  test('déplacements, pause et position', () async {
    await player.setAudioSources([
      file(0, 60000),
      file(1, 60000),
    ], initialPosition: const Duration(seconds: 20));
    expect(player.position.inMilliseconds, closeTo(20000, 200));
    unawaited(player.play());
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(player.position.inMilliseconds, closeTo(21000, 400));
    await player.seek(const Duration(seconds: 40));
    expect(player.position.inMilliseconds, closeTo(40000, 300));
    await player.pause();
    final p = player.position;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(player.position, p);
    // Changement de morceau en pause : il reste en pause.
    await player.seek(const Duration(seconds: 10), index: 1);
    await until(() => player.processingState == ProcessingState.ready, 'prêt');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(player.currentIndex, 1);
    expect(player.position.inMilliseconds, closeTo(10000, 200));
    await player.seekToPrevious();
    await until(() => player.processingState == ProcessingState.ready, 'prêt');
    expect(player.currentIndex, 0);
  }, skip: skip);

  test('ajout, retrait et remplacement pendant la lecture', () async {
    await player.setAudioSources([file(0, 1500), file(1, 400), file(2, 400)]);
    final tags = <Object?>[];
    final sub = player.sequenceStateStream
        .map((s) => s.currentSource?.tag)
        .distinct()
        .listen(tags.add);
    addTearDown(sub.cancel);
    unawaited(player.play());
    await player.insertAudioSource(1, file(9, 400)); // à jouer ensuite
    await player.removeAudioSourceAt(2); // le 1
    await player.addAudioSource(file(8, 400));
    await until(
      () => player.processingState == ProcessingState.completed,
      'fin',
    );
    expect(tags, [0, 9, 2, 8]);
    // Remplacer le morceau en cours (changement de qualité).
    await player.pause();
    await player.setAudioSources([file(0, 9000), file(1, 9000)]);
    await player.removeAudioSourceAt(0);
    await player.insertAudioSource(0, file(7, 9000));
    await player.seek(const Duration(seconds: 4), index: 0);
    await until(
      () =>
          player.sequenceState.currentSource?.tag == 7 &&
          player.processingState == ProcessingState.ready,
      'remplacement',
    );
    expect(player.position.inMilliseconds, closeTo(4000, 200));
  }, skip: skip);

  test('réseau : clé dans les en-têtes, erreurs signalées', () async {
    const auth = 'MediaBrowser Client="J", Device="D", Token="abc, d=e"';
    final got = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      got.add(r.headers.value('authorization'));
      if (r.uri.path != '/ok') {
        r.response.statusCode = 404;
      } else {
        final body = _wav(2000);
        // Plages d'octets acceptées, comme Jellyfin.
        final m = RegExp(r'bytes=(\d+)-(\d*)')
            .firstMatch(r.headers.value('range') ?? '');
        final from = int.parse(m?[1] ?? '0');
        final last = m?[2] ?? '';
        final to = last.isEmpty ? body.length - 1 : int.parse(last);
        if (m != null) {
          r.response.statusCode = 206;
          r.response.headers.set(
            'content-range',
            'bytes $from-$to/${body.length}',
          );
        }
        r.response.headers.set('accept-ranges', 'bytes');
        r.response.headers.contentType = ContentType('audio', 'wav');
        r.response.contentLength = to + 1 - from;
        r.response.add(body.sublist(from, to + 1));
      }
      await r.response.close();
    });
    Uri url(String p) => Uri.parse('http://127.0.0.1:${server.port}/$p');
    final h = {'Authorization': auth};
    final d = await player.setAudioSource(
      AudioSource.uri(url('ok'), headers: h),
    );
    expect(d!.inMilliseconds, closeTo(2000, 50));
    expect(got.toSet(), {auth});
    await expectLater(
      player.setAudioSource(AudioSource.uri(url('absent'), headers: h)),
      throwsA(isA<PlayerException>()),
    );
    // Le lecteur sert encore après une erreur.
    expect(await player.setAudioSource(file(0, 500)), isNotNull);
  }, skip: skip);

  test('égaliseur', () async {
    expect(equalizerFilters('{"enabled":false,"gains":[5]}'), '');
    expect(
      equalizerFilters(
        '{"enabled":true,"preamp":-3.0,"gains":[6,0,1.5,0,0,0,0,0,0,-2]}',
      ),
      'lavfi=[volume=-3.0dB,bass=f=31:t=q:w=1.1:g=6.0,'
      'equalizer=f=125:t=q:w=1.1:g=1.5,treble=f=16000:t=q:w=1.1:g=-2.0]',
    );
    if (skip != null) return;
    await player.setAudioSource(file(0, 5000));
    unawaited(player.play());
    applyDesktopEqualizer(
      '{"enabled":true,"preamp":-3.0,"gains":[6,1,1,1,1,1,1,1,1,-2]}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(player.playing, isTrue);
    expect(player.position.inMilliseconds, greaterThan(300));
    expect(desktopFiltersApplied(), isTrue);
    applyDesktopEqualizer('{"enabled":false}');
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
}
