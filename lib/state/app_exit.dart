import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../device.dart';
import 'quit_now.dart';

/// Fermeture de l'application.
///
/// Android : application glissée hors des applications récentes. Sans cela,
/// elle restait active en arrière-plan après avoir joué de la musique (même
/// en pause). On arrête tout proprement, puis elle se ferme vraiment.
///
/// Windows : même échange avec la fenêtre (windows/runner/flutter_window.cpp).
/// Linux : Flutter transmet lui-même la demande de fermeture, puis on quitte
/// tout de suite (voir quit_now_native.dart).
class AppExit {
  static const _channel = MethodChannel('app.jellymusic/app');

  static AppLifecycleListener? _listener;
  static Future<void> Function()? _cleanup;

  /// [cleanup] : arrêter la lecture, les téléchargements… (2 s au plus).
  static void onTaskRemoved(Future<void> Function() cleanup) {
    _cleanup = cleanup;
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.linux) {
      _listener ??= AppLifecycleListener(
        onExitRequested: () async {
          await _clean();
          quitNow();
          return AppExitResponse.exit;
        },
      );
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android && !isDesktop) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'taskRemoved') return;
      await _clean();
      await _channel.invokeMethod('exit');
    });
    _channel.invokeMethod<bool>('hookTaskRemoved').then((ok) {
      if (ok != true) debugPrint('Fermeture : crochet non installé');
    }, onError: (Object e) => debugPrint('Fermeture : $e'));
  }

  static Future<void> _clean() async {
    try {
      await _cleanup?.call().timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('Fermeture : $e');
    }
  }

  /// Windows et Linux : ferme l'application (relance après une mise à jour).
  static Future<void> quit() async {
    await _clean();
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await _channel.invokeMethod('exit');
    } else {
      quitNow();
    }
  }
}
