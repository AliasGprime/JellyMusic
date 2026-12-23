// Remplacement des fichiers sous Windows et Linux ; vide sur le web.
export 'desktop_install_stub.dart'
    if (dart.library.io) 'desktop_install_native.dart';
