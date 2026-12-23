import '../device.dart';
import 'android_eq.dart';
import 'desktop_audio.dart';

/// Android : égaliseur intégré du téléphone (voir android_eq.dart) ; Windows
/// et Linux : filtres de mpv.
bool get equalizerSupported => androidEqualizer != null || isDesktop;

void applyEqualizer(String json) =>
    isDesktop ? applyDesktopEqualizer(json) : applyAndroidEqualizer(json);

void applyOutputGain(double db) {}
