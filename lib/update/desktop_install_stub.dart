Future<void> installDesktopUpdate(
  String url, {
  required String? sha256Hex,
  required bool Function() cancelled,
  required void Function(double) onProgress,
}) => throw UnsupportedError('Web');

Future<void> cleanUpOldFiles() async {}
