import 'dart:ffi';

/// Linux : fin immédiate, une fois tout arrêté et enregistré. La fermeture
/// normale de Flutter démonte l'affichage pendant qu'il sert encore, et
/// l'application se terminait par un plantage.
void quitNow() {
  DynamicLibrary.process()
      .lookupFunction<Void Function(Int), void Function(int)>('_exit')(0);
}
