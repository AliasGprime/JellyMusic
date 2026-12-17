/// Téléchargement en mémoire : version web seulement.
class MemoryDownload {
  MemoryDownload(String url);

  /// Adresse locale de la chanson en mémoire, une fois téléchargée.
  Future<String> get url => Future.error(UnsupportedError('web seulement'));

  void cancel() {}
}

/// Libère la mémoire d'une chanson téléchargée par [MemoryDownload].
void releaseMemory(String url) {}
