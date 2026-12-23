import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Accès minimal à libmpv (https://mpv.io) : juste ce qu'il faut pour lire
/// de la musique. Windows : libmpv-2.dll fournie avec l'application ; Linux :
/// celle du paquet « mpv » du système.
class Mpv {
  static final _lib = _MpvLib();

  /// Vrai depuis mpv 0.38 : « loadfile » prend une position en plus.
  static final bool _loadfileHasIndex =
      _lib.clientApiVersion() >= (2 << 16 | 3);

  final Pointer<Void> _ctx;
  late final NativeCallable<Void Function(Pointer<Void>)> _wakeup;
  final void Function(MpvEvent) onEvent;
  bool _closed = false;

  Mpv._(this._ctx, this.onEvent) {
    _wakeup = NativeCallable<Void Function(Pointer<Void>)>.listener(
      (Pointer<Void> _) => _drain(),
    );
  }

  /// Ouvre un lecteur avec ces options. Une option inconnue de cette version
  /// de mpv est ignorée.
  factory Mpv.open(
    Map<String, String> options, {
    required Map<String, int> observe,
    required void Function(MpvEvent) onEvent,
  }) {
    // mpv refuse de démarrer si les nombres du système utilisent la virgule
    // (français) : GTK a choisi la langue du système au lancement.
    if (Platform.isLinux) {
      using((a) {
        final setlocale = DynamicLibrary.process()
            .lookupFunction<
              Pointer<Utf8> Function(Int, Pointer<Utf8>),
              Pointer<Utf8> Function(int, Pointer<Utf8>)
            >('setlocale');
        const lcNumeric = 1;
        setlocale(lcNumeric, 'C'.toNativeUtf8(allocator: a));
      });
    }
    final ctx = _lib.create();
    if (ctx == nullptr) throw StateError('mpv ne démarre pas');
    final m = Mpv._(ctx, onEvent);
    using((a) {
      options.forEach((k, v) {
        _lib.setOptionString(
          ctx,
          k.toNativeUtf8(allocator: a),
          v.toNativeUtf8(allocator: a),
        );
      });
      final r = _lib.initialize(ctx);
      if (r < 0) {
        _lib.terminateDestroy(ctx);
        m._closed = true;
        m._wakeup.close();
        throw StateError('mpv ne démarre pas (code $r)');
      }
      observe.forEach((name, format) {
        _lib.observeProperty(ctx, 0, name.toNativeUtf8(allocator: a), format);
      });
      _lib.requestLogMessages(ctx, 'error'.toNativeUtf8(allocator: a));
    });
    _lib.setWakeupCallback(ctx, m._wakeup.nativeFunction, nullptr);
    m._drain();
    return m;
  }

  /// Commande mpv ; vrai si elle est acceptée.
  bool command(List<String> args) {
    if (_closed) return false;
    return using((a) {
      final list = a<Pointer<Utf8>>(args.length + 1);
      for (var i = 0; i < args.length; i++) {
        list[i] = args[i].toNativeUtf8(allocator: a);
      }
      list[args.length] = nullptr;
      return _lib.command(_ctx, list) >= 0;
    });
  }

  /// Ajoute [url] à la liste de mpv ([mode] : replace ou append), à lire à
  /// partir de [start]. Renvoie l'identifiant donné par mpv, ou null.
  int? loadfile(String url, String mode, {Duration? start}) {
    final options = start == null || start <= Duration.zero
        ? 'start=none'
        : 'start=${start.inMilliseconds / 1000}';
    final ok = command([
      'loadfile',
      url,
      mode,
      if (_loadfileHasIndex) '-1',
      options,
    ]);
    if (!ok) return null;
    final count = int.tryParse(get('playlist-count') ?? '') ?? 0;
    return int.tryParse(get('playlist/${count - 1}/id') ?? '');
  }

  bool set(String name, String value) {
    if (_closed) return false;
    return using(
      (a) =>
          _lib.setPropertyString(
            _ctx,
            name.toNativeUtf8(allocator: a),
            value.toNativeUtf8(allocator: a),
          ) >=
          0,
    );
  }

  String? get(String name) {
    if (_closed) return null;
    return using((a) {
      final p = _lib.getPropertyString(_ctx, name.toNativeUtf8(allocator: a));
      if (p == nullptr) return null;
      final s = p.toDartString();
      _lib.free(p.cast());
      return s;
    });
  }

  void _drain() {
    while (!_closed) {
      final e = _lib.waitEvent(_ctx, 0).ref;
      if (e.id == MpvEvent.none) return;
      onEvent(MpvEvent._read(e));
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _lib.setWakeupCallback(_ctx, nullptr, nullptr);
    _lib.terminateDestroy(_ctx);
    _wakeup.close();
  }
}

/// Évènement de mpv, copié en Dart.
class MpvEvent {
  static const none = 0;
  static const logMessage = 2;
  static const startFile = 6;
  static const endFile = 7;
  static const fileLoaded = 8;
  static const playbackRestart = 21;
  static const propertyChange = 22;

  static const formatFlag = 3;
  static const formatDouble = 5;

  /// Raisons de fin d'un fichier.
  static const endEof = 0;
  static const endError = 4;

  final int id;

  /// Fichier concerné (startFile, endFile).
  final int entry;
  final int reason;

  /// Propriété et valeur (double, bool ou null), ou texte du journal.
  final String name;
  final Object? value;

  const MpvEvent(
    this.id, {
    this.entry = 0,
    this.reason = 0,
    this.name = '',
    this.value,
  });

  static MpvEvent _read(_Event e) {
    switch (e.id) {
      case startFile:
        return MpvEvent(e.id, entry: e.data.cast<Int64>().value);
      case endFile:
        final d = e.data.cast<_EndFile>().ref;
        return MpvEvent(
          e.id,
          entry: d.entry,
          reason: d.reason,
          value: d.error < 0
              ? Mpv._lib.errorString(d.error).toDartString()
              : null,
        );
      case logMessage:
        final d = e.data.cast<_Log>().ref;
        return MpvEvent(
          e.id,
          name: d.prefix.toDartString(),
          value: d.text.cast<Utf8>().toDartString().trim(),
        );
      case propertyChange:
        final d = e.data.cast<_Property>().ref;
        return MpvEvent(
          e.id,
          name: d.name.toDartString(),
          value: switch (d.format) {
            formatFlag => d.data.cast<Int>().value != 0,
            formatDouble => d.data.cast<Double>().value,
            _ => null,
          },
        );
      default:
        return MpvEvent(e.id);
    }
  }
}

final class _Event extends Struct {
  @Int()
  external int id;
  @Int()
  external int error;
  @Uint64()
  external int userdata;
  external Pointer<Void> data;
}

final class _EndFile extends Struct {
  @Int()
  external int reason;
  @Int()
  external int error;
  @Int64()
  external int entry;
}

final class _Property extends Struct {
  external Pointer<Utf8> name;
  @Int()
  external int format;
  external Pointer<Void> data;
}

final class _Log extends Struct {
  external Pointer<Utf8> prefix;
  external Pointer<Utf8> level;
  external Pointer<Utf8> text;
}

typedef _Str = Pointer<Utf8>;
typedef _Ctx = Pointer<Void>;

class _MpvLib {
  static DynamicLibrary _open() {
    if (Platform.isWindows) return DynamicLibrary.open('libmpv-2.dll');
    try {
      return DynamicLibrary.open('libmpv.so.2');
    } catch (_) {
      return DynamicLibrary.open('libmpv.so');
    }
  }

  final DynamicLibrary _l = _open();

  late final clientApiVersion = _l
      .lookupFunction<UnsignedLong Function(), int Function()>(
        'mpv_client_api_version',
      );
  late final create = _l.lookupFunction<_Ctx Function(), _Ctx Function()>(
    'mpv_create',
  );
  late final initialize = _l
      .lookupFunction<Int Function(_Ctx), int Function(_Ctx)>('mpv_initialize');
  late final terminateDestroy = _l
      .lookupFunction<Void Function(_Ctx), void Function(_Ctx)>(
        'mpv_terminate_destroy',
      );
  late final setOptionString = _l
      .lookupFunction<
        Int Function(_Ctx, _Str, _Str),
        int Function(_Ctx, _Str, _Str)
      >('mpv_set_option_string');
  late final setPropertyString = _l
      .lookupFunction<
        Int Function(_Ctx, _Str, _Str),
        int Function(_Ctx, _Str, _Str)
      >('mpv_set_property_string');
  late final getPropertyString = _l
      .lookupFunction<_Str Function(_Ctx, _Str), _Str Function(_Ctx, _Str)>(
        'mpv_get_property_string',
      );
  late final free = _l.lookupFunction<Void Function(_Ctx), void Function(_Ctx)>(
    'mpv_free',
  );
  late final command = _l
      .lookupFunction<
        Int Function(_Ctx, Pointer<_Str>),
        int Function(_Ctx, Pointer<_Str>)
      >('mpv_command');
  late final observeProperty = _l
      .lookupFunction<
        Int Function(_Ctx, Uint64, _Str, Int),
        int Function(_Ctx, int, _Str, int)
      >('mpv_observe_property');
  late final requestLogMessages = _l
      .lookupFunction<Int Function(_Ctx, _Str), int Function(_Ctx, _Str)>(
        'mpv_request_log_messages',
      );
  late final waitEvent = _l
      .lookupFunction<
        Pointer<_Event> Function(_Ctx, Double),
        Pointer<_Event> Function(_Ctx, double)
      >('mpv_wait_event');
  late final setWakeupCallback = _l
      .lookupFunction<
        Void Function(
          _Ctx,
          Pointer<NativeFunction<Void Function(Pointer<Void>)>>,
          Pointer<Void>,
        ),
        void Function(
          _Ctx,
          Pointer<NativeFunction<Void Function(Pointer<Void>)>>,
          Pointer<Void>,
        )
      >('mpv_set_wakeup_callback');
  late final errorString = _l
      .lookupFunction<_Str Function(Int), _Str Function(int)>(
        'mpv_error_string',
      );
}
