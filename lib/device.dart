import 'package:flutter/foundation.dart';

/// Version pour ordinateur (Windows ou Linux).
bool get isDesktop =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

/// « sur … » : où se trouvent les réglages et les fichiers.
String get thisDevice => kIsWeb
    ? 'ce navigateur'
    : isDesktop
    ? 'cet ordinateur'
    : 'ce téléphone';

String get theDevice => isDesktop ? 'l\'ordinateur' : 'le téléphone';

String get ofDevice => isDesktop ? 'de l\'ordinateur' : 'du téléphone';
