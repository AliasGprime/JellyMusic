import 'dart:js_interop';

@JS('AbortController')
extension type _AbortController._(JSObject _) implements JSObject {
  external factory _AbortController();
  external JSObject get signal;
  external void abort();
}

extension type _FetchInit._(JSObject _) implements JSObject {
  external factory _FetchInit({JSObject signal});
}

extension type _Response._(JSObject _) implements JSObject {
  external bool get ok;
  external int get status;
  external JSPromise<JSObject> blob();
}

@JS('fetch')
external JSPromise<_Response> _fetch(JSString url, _FetchInit init);

@JS('URL.createObjectURL')
external JSString _createObjectUrl(JSObject blob);

@JS('URL.revokeObjectURL')
external void _revokeObjectUrl(JSString url);

/// Télécharge toute la chanson [url] dans la mémoire du navigateur.
///
/// Un flux converti par Jellyfin ne sait pas reprendre au milieu : quand le
/// navigateur reprend un téléchargement interrompu (ou se déplace dans la
/// chanson), Jellyfin renvoie la chanson depuis le début et la lecture gèle.
/// Une copie en mémoire, elle, se lit et se parcourt librement.
class MemoryDownload {
  final _abort = _AbortController();
  late final Future<String> url = _run();
  final String _src;

  MemoryDownload(this._src);

  Future<String> _run() async {
    final r = await _fetch(_src.toJS, _FetchInit(signal: _abort.signal)).toDart;
    if (!r.ok) throw StateError('HTTP ${r.status}');
    final blob = await r.blob().toDart;
    return _createObjectUrl(blob).toDart;
  }

  /// Abandonne le téléchargement (chanson qui n'est plus utile).
  void cancel() => _abort.abort();
}

/// Libère la mémoire d'une chanson téléchargée par [MemoryDownload].
void releaseMemory(String url) => _revokeObjectUrl(url.toJS);
