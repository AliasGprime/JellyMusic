import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service_mpris/audio_service_mpris.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'mpv.dart';

/// Moteur audio de Windows et Linux : just_audio joué par mpv.
///
/// C'est JellyMusic qui décide de l'ordre (aléatoire, répétition) : mpv ne
/// connaît que le morceau en cours et le suivant, préparé d'avance pour
/// enchaîner sans silence. La file affichée est donc toujours celle qui joue.
JustAudioPlatform createDesktopAudio() => _DesktopAudio();

/// Linux : commandes multimédias du bureau (KDE, GNOME…) par MPRIS. À appeler
/// avant JustAudioBackground.init. Windows n'a rien à préparer.
void prepareDesktopMediaControls() {
  if (!Platform.isLinux) return;
  AudioServiceMpris.init(
    dBusName: 'jellymusic',
    identity: 'JellyMusic',
    desktopEntry: 'app.jellymusic',
    canControl: true,
    canPlay: true,
    canPause: true,
    canGoNext: true,
    canGoPrevious: true,
  );
}

/// Options de mpv ajoutées par les tests (ex. sortie muette).
@visibleForTesting
Map<String, String> desktopTestOptions = {};

class _DesktopAudio extends JustAudioPlatform {
  final _players = <String, _DesktopPlayer>{};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      _players[request.id] = _DesktopPlayer(request.id);

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    _players.remove(request.id)?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    for (final p in _players.values) {
      p.close();
    }
    _players.clear();
    return DisposeAllPlayersResponse();
  }
}

// ---- Égaliseur ----

const _bandHz = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

/// Filtres en cours, communs aux deux lecteurs du fondu enchaîné.
String _filters = '';
final _open = <_DesktopPlayer>{};
Timer? _filterTimer;

/// Applique les réglages (JSON de EqSettings), une fois que les curseurs ne
/// bougent plus : chaque changement recrée la chaîne audio.
void applyDesktopEqualizer(String json) {
  final next = equalizerFilters(json);
  if (next == _filters) return;
  _filters = next;
  _filterTimer?.cancel();
  _filterTimer = Timer(const Duration(milliseconds: 150), () {
    for (final p in _open) {
      p._mpv.set('af', _filters);
    }
  });
}

/// Vrai si mpv a accepté les filtres en cours.
@visibleForTesting
bool desktopFiltersApplied() =>
    _open.every((p) => (p._mpv.get('af') ?? '').isEmpty == _filters.isEmpty);

/// Mêmes filtres que la version web : une bande grave et une bande aiguë en
/// plateau, les autres en cloche.
@visibleForTesting
String equalizerFilters(String json) {
  final j = jsonDecode(json) as Map<String, dynamic>;
  if (j['enabled'] != true) return '';
  final preamp = ((j['preamp'] as num?) ?? 0).toDouble();
  final gains = [
    for (final g in (j['gains'] as List? ?? const [])) (g as num).toDouble(),
  ];
  final parts = [if (preamp != 0) 'volume=${preamp}dB'];
  for (var i = 0; i < gains.length && i < _bandHz.length; i++) {
    if (gains[i] == 0) continue;
    final type = i == 0
        ? 'bass'
        : i == _bandHz.length - 1
        ? 'treble'
        : 'equalizer';
    parts.add('$type=f=${_bandHz[i]}:t=q:w=1.1:g=${gains[i]}');
  }
  return parts.isEmpty ? '' : 'lavfi=[${parts.join(',')}]';
}

// ---- Lecteur ----

class _DesktopPlayer extends AudioPlayerPlatform {
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();
  late final Mpv _mpv;

  List<AudioSourceMessage> _items = [];
  List<int> _order = [];
  bool _shuffle = false;
  LoopModeMessage _loop = LoopModeMessage.off;
  bool _playing = false;

  int _index = 0;
  ProcessingStateMessage _state = ProcessingStateMessage.idle;
  Duration _position = Duration.zero;
  DateTime _positionAt = DateTime.now();
  Duration _buffered = Duration.zero;
  Duration? _duration;
  double _speed = 1;
  int? _errorCode;
  String? _errorMessage;

  /// Fichiers de mpv : celui en cours et le suivant déjà préparé.
  int? _entry;
  int? _nextEntry;
  int _nextIndex = -1;
  AudioSourceMessage? _nextItem;
  bool _loaded = false;

  /// Dernier fichier réellement commencé par mpv : ses évènements arrivent
  /// parfois après la demande d'en ouvrir un autre.
  int? _started;

  /// Déplacement demandé pendant l'ouverture du fichier.
  Duration? _pendingSeek;
  bool _seeking = false;
  Completer<void>? _seekDone;
  Completer<void>? _loadDone;
  Map<String, String> _headers = const {};

  _DesktopPlayer(super.id) {
    _mpv = Mpv.open(
      {
        'config': 'no',
        'terminal': 'no',
        'load-scripts': 'no',
        // Scripts internes de mpv (affichage, menus) : inutiles pour de la
        // musique, et leur LuaJIT a fait planter l'application sous Linux.
        for (final script in const [
          'auto-profiles',
          'commands',
          'console',
          'context-menu',
          'positioning',
          'select',
          'stats-overlay',
        ])
          'load-$script': 'no',
        'osc': 'no',
        'clipboard-backends': '',
        'ytdl': 'no',
        'input-default-bindings': 'no',
        'input-media-keys': 'no', // déjà gérées par audio_service
        'media-controls': 'no',
        'vid': 'no',
        'sid': 'no',
        'vo': 'null',
        'autoload-files': 'no',
        'idle': 'yes',
        'pause': 'yes',
        'audio-client-name': 'JellyMusic',
        'title': 'JellyMusic',
        'force-media-title': 'JellyMusic',
        'gapless-audio': 'weak',
        'prefetch-playlist': 'yes',
        'cache': 'yes',
        'demuxer-max-bytes': '64MiB',
        'demuxer-max-back-bytes': '64MiB',
        'network-timeout': '30',
        'replaygain': 'no', // la normalisation de JellyMusic s'en charge
        if (_filters.isNotEmpty) 'af': _filters,
        ...desktopTestOptions,
      },
      observe: {
        'time-pos': MpvEvent.formatDouble,
        'duration': MpvEvent.formatDouble,
        'demuxer-cache-time': MpvEvent.formatDouble,
        'paused-for-cache': MpvEvent.formatFlag,
      },
      onEvent: _onEvent,
    );
    _open.add(this);
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  void close() {
    if (!_open.remove(this)) return;
    _mpv.close();
    _finish(_seekDone);
    _finish(_loadDone);
    _events.close();
    _data.close();
  }

  static void _finish(Completer<void>? c) {
    if (c != null && !c.isCompleted) c.complete();
  }

  void _setPosition(Duration p) {
    _position = p;
    _positionAt = DateTime.now();
  }

  /// Position à cet instant : just_audio la calcule lui-même entre deux
  /// évènements.
  Duration get _expected => _playing && _state == ProcessingStateMessage.ready
      ? _position + (DateTime.now().difference(_positionAt)) * _speed
      : _position;

  void _emit() {
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: _state,
        updateTime: _positionAt,
        updatePosition: _position,
        bufferedPosition: _buffered,
        duration: _duration,
        icyMetadata: null,
        currentIndex: _items.isEmpty ? null : _index,
        androidAudioSessionId: null,
        errorCode: _errorCode,
        errorMessage: _errorMessage,
      ),
    );
  }

  // ---- Évènements de mpv ----

  void _onEvent(MpvEvent e) {
    switch (e.id) {
      case MpvEvent.startFile:
        _started = e.entry;
        if (e.entry != _nextEntry || _nextEntry == null) return;
        // mpv passe au morceau préparé.
        _entry = _nextEntry;
        _index = _nextIndex;
        _nextEntry = null;
        _nextItem = null;
        _loaded = false;
        _duration = null;
        _buffered = Duration.zero;
        _seeking = false;
        _finish(_seekDone);
        _setPosition(Duration.zero);
        _mpv.command(['playlist-remove', '0']);
        _emit();
        _prepareNext();
      case MpvEvent.fileLoaded:
        if (_entry == null || _started != _entry) return;
        _loaded = true;
        final to = _pendingSeek;
        _pendingSeek = null;
        if (to != null) _seekTo(to);
        _state = ProcessingStateMessage.ready;
        _readDuration();
        _setPosition(_position);
        _emit();
        _finish(_loadDone);
      case MpvEvent.playbackRestart:
        if (!_loaded) return;
        _seeking = false;
        _finish(_seekDone);
        _readPosition();
        _emit();
      case MpvEvent.endFile:
        if (e.entry != _entry) return;
        if (e.reason == MpvEvent.endError) {
          _fail('${e.value ?? 'erreur inconnue'}');
        } else if (e.reason == MpvEvent.endEof && _nextEntry == null) {
          _entry = null;
          _loaded = false;
          _seeking = false;
          _finish(_seekDone);
          _state = ProcessingStateMessage.completed;
          _setPosition(_duration ?? _position);
          _emit();
        }
      case MpvEvent.propertyChange:
        _onProperty(e.name, e.value);
      case MpvEvent.logMessage:
        debugPrint('mpv [${e.name}] ${_withoutKeys('${e.value}')}');
    }
  }

  /// Le journal ne doit pas contenir la clé d'accès au serveur.
  static String _withoutKeys(String s) => s.replaceAll(
    RegExp(r'(api_?key=)[^&\s]+', caseSensitive: false),
    'clé=…',
  );

  void _onProperty(String name, Object? v) {
    switch (name) {
      case 'time-pos' when v is double:
        if (_seeking || !_loaded || _pendingSeek != null) return;
        final p = _seconds(v);
        // Seulement les écarts : la position avance toute seule entre deux.
        final gap = (p - _expected).inMilliseconds.abs();
        final age = DateTime.now().difference(_positionAt).inSeconds;
        if (gap < 150 && age < 5) return;
        _setPosition(p);
        _emit();
      case 'duration' when v is double:
        if (!_loaded) return;
        final d = _seconds(v);
        if (_duration == d) return;
        _duration = d;
        _emit();
      case 'demuxer-cache-time' when v is double:
        final b = _seconds(v);
        if ((b - _buffered).inMilliseconds.abs() < 1000) return;
        _buffered = b;
        _emit();
      case 'paused-for-cache' when v is bool:
        if (!_loaded) return;
        final s = v
            ? ProcessingStateMessage.buffering
            : ProcessingStateMessage.ready;
        if (s == _state) return;
        _setPosition(_expected);
        _state = s;
        _emit();
    }
  }

  static Duration _seconds(double seconds) =>
      Duration(microseconds: (seconds * 1e6).round());

  void _readDuration() {
    final d = double.tryParse(_mpv.get('duration') ?? '');
    if (d != null && d > 0) _duration = _seconds(d);
  }

  void _readPosition() {
    final p = double.tryParse(_mpv.get('time-pos') ?? '');
    if (p != null && p >= 0) _setPosition(_seconds(p));
  }

  void _fail(String message) {
    _entry = _nextEntry = null;
    _nextItem = null;
    _loaded = false;
    _mpv.command(['stop']);
    _state = ProcessingStateMessage.idle;
    _errorCode = 1;
    _errorMessage = message;
    _emit();
    _finish(_seekDone);
    _finish(_loadDone);
  }

  // ---- File ----

  String? _urlOf(AudioSourceMessage s) {
    if (s is! UriAudioSourceMessage) return null;
    final uri = Uri.parse(s.uri);
    return uri.isScheme('file') ? uri.toFilePath() : s.uri;
  }

  /// En-têtes de connexion au serveur (les mêmes pour tous les morceaux).
  void _useHeaders(AudioSourceMessage s) {
    final h = s is UriAudioSourceMessage ? s.headers : null;
    if (h == null || mapEquals(h, _headers)) return;
    _headers = Map.of(h);
    _mpv.command(['change-list', 'http-header-fields', 'clr', '']);
    h.forEach((k, v) {
      _mpv.command(['change-list', 'http-header-fields', 'append', '$k: $v']);
    });
  }

  /// Ouvre le morceau [i] à la position [start]. [state] : « loading »
  /// seulement pour une nouvelle file, car just_audio ignore alors les
  /// déplacements.
  void _openItem(
    int i,
    Duration start, {
    ProcessingStateMessage state = ProcessingStateMessage.buffering,
  }) {
    _index = i;
    _nextEntry = null;
    _nextItem = null;
    _pendingSeek = null;
    _loaded = false;
    _seeking = false;
    _finish(_seekDone);
    _errorCode = null;
    _errorMessage = null;
    _duration = null;
    _buffered = start;
    _state = state;
    _setPosition(start);
    _emit();
    final url = _urlOf(_items[i]);
    if (url == null) return _fail('type de morceau non pris en charge');
    _useHeaders(_items[i]);
    _mpv.set('pause', _playing ? 'no' : 'yes');
    _entry = _mpv.loadfile(url, 'replace', start: start);
    if (_entry == null) return _fail('fichier refusé par mpv');
    _prepareNext();
  }

  int? _following() {
    if (_items.isEmpty) return null;
    final order = _shuffle && _order.length == _items.length
        ? _order
        : [for (var i = 0; i < _items.length; i++) i];
    final at = order.indexOf(_index);
    if (at + 1 < order.length) return order[at + 1];
    return _loop == LoopModeMessage.all ? order.first : null;
  }

  /// Donne à mpv le morceau qui suivra celui en cours (ou le remplace, si
  /// l'ordre a changé).
  void _prepareNext() {
    if (_entry == null) return;
    final i = _following();
    final item = i == null ? null : _items[i];
    if (_nextEntry != null) {
      if (identical(item, _nextItem)) {
        _nextIndex = i!;
        return;
      }
      // mpv vient tout juste d'y passer : l'évènement arrive, il rappellera
      // cette fonction.
      if (_mpv.get('playlist-pos') == '1') return;
      _mpv.command(['playlist-remove', '1']);
      _nextEntry = null;
      _nextItem = null;
    }
    if (item == null) return;
    final url = _urlOf(item);
    if (url == null) return;
    _useHeaders(item);
    _nextEntry = _mpv.loadfile(url, 'append');
    _nextIndex = i!;
    _nextItem = item;
  }

  // ---- Commandes de just_audio ----

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final s = request.audioSourceMessage;
    if (s is ConcatenatingAudioSourceMessage) {
      _items = List.of(s.children);
      _order = List.of(s.shuffleOrder);
    } else {
      _items = [s];
      _order = [0];
    }
    _finish(_loadDone);
    if (_items.isEmpty) {
      _entry = _nextEntry = null;
      _mpv.command(['stop']);
      _state = ProcessingStateMessage.idle;
      _emit();
      return LoadResponse(duration: null);
    }
    final done = _loadDone = Completer<void>();
    _openItem(
      (request.initialIndex ?? 0).clamp(0, _items.length - 1),
      request.initialPosition ?? Duration.zero,
      state: ProcessingStateMessage.loading,
    );
    await done.future;
    if (identical(done, _loadDone) && _errorMessage != null) {
      throw PlatformException(code: '$_errorCode', message: _errorMessage);
    }
    return LoadResponse(duration: _duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _setPosition(_position);
    _playing = true;
    _mpv.set('pause', 'no');
    _emit();
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _setPosition(_expected);
    _playing = false;
    _mpv.set('pause', 'yes');
    _emit();
    return PauseResponse();
  }

  void _seekTo(Duration to) {
    _seeking = true;
    _setPosition(to);
    _mpv.command(['seek', '${to.inMilliseconds / 1000}', 'absolute']);
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    if (_items.isEmpty) return SeekResponse();
    final to = request.position ?? Duration.zero;
    final i = (request.index ?? _index).clamp(0, _items.length - 1);
    if (i != _index || _entry == null) {
      _openItem(i, to);
      return SeekResponse();
    }
    if (!_loaded) {
      _pendingSeek = to;
      _setPosition(to);
      _emit();
      return SeekResponse();
    }
    _finish(_seekDone);
    final done = _seekDone = Completer<void>();
    _seekTo(to);
    _emit();
    await done.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    return SeekResponse();
  }

  /// Le volume de mpv suit une courbe cubique ; JellyMusic donne un facteur
  /// d'amplitude (le fondu enchaîné et la normalisation en dépendent).
  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    final v = 100 * math.pow(request.volume.clamp(0.0, 1.0), 1 / 3);
    _mpv.set('volume', v.toStringAsFixed(3));
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async {
    _setPosition(_expected);
    _speed = request.speed;
    _mpv.set('speed', '$_speed');
    _emit();
    return SetSpeedResponse();
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async => SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    _loop = request.loopMode;
    _mpv.set('loop-file', _loop == LoopModeMessage.one ? 'inf' : 'no');
    _prepareNext();
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async {
    _shuffle = request.shuffleMode == ShuffleModeMessage.all;
    _prepareNext();
    return SetShuffleModeResponse();
  }

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async {
    final s = request.audioSourceMessage;
    if (s is ConcatenatingAudioSourceMessage) _order = List.of(s.shuffleOrder);
    _prepareNext();
    return SetShuffleOrderResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest request,
  ) async {
    final wasEmpty = _items.isEmpty;
    _items.insertAll(request.index, request.children);
    _order = List.of(request.shuffleOrder);
    if (!wasEmpty && request.index <= _index) _index += request.children.length;
    _prepareNext();
    _emit();
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest request,
  ) async {
    final from = request.startIndex, to = request.endIndex;
    _items.removeRange(from, to);
    _order = List.of(request.shuffleOrder);
    if (_index >= to) {
      _index -= to - from;
      _prepareNext();
      _emit();
    } else if (_index >= from) {
      // Le morceau en cours est retiré : on passe à celui qui prend sa place.
      if (_items.isEmpty) {
        _index = 0;
        _entry = _nextEntry = null;
        _nextItem = null;
        _loaded = false;
        _mpv.command(['stop']);
        _state = ProcessingStateMessage.idle;
        _emit();
      } else {
        _openItem(math.min(from, _items.length - 1), Duration.zero);
      }
    } else {
      _prepareNext();
      _emit();
    }
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
    ConcatenatingMoveRequest request,
  ) async {
    final current = _items[_index];
    _items.insert(request.newIndex, _items.removeAt(request.currentIndex));
    _order = List.of(request.shuffleOrder);
    _index = _items.indexWhere((x) => identical(x, current));
    _prepareNext();
    _emit();
    return ConcatenatingMoveResponse();
  }

  // Réglages propres aux téléphones : sans objet ici.

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async => SetAndroidAudioAttributesResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
  setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async => SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    close();
    return DisposeResponse();
  }
}
