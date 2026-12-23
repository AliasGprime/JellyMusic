// Moteur audio des versions Windows et Linux (mpv). dart:ffi n'existe pas
// sur le web : la page web n'en reçoit qu'une version vide.
export 'desktop_audio_stub.dart'
    if (dart.library.ffi) 'desktop_audio_native.dart';
