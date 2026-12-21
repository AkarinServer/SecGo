import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

@JS('Blob')
extension type _JsBlob._(JSObject _) implements JSObject {
  external factory _JsBlob(JSArray<JSAny> parts, JSObject options);
}

@JS('URL.createObjectURL')
external String _createObjectUrl(_JsBlob blob);

@JS('URL.revokeObjectURL')
external void _revokeObjectUrl(String url);

@JS('document.createElement')
external _JsAnchorElement _createElement(String tag);

extension type _JsAnchorElement._(JSObject _) implements JSObject {
  external set href(String value);
  external set download(String value);
  external void click();
}

@JS('Object.fromEntries')
external JSObject _objectFromEntries(JSArray<JSArray<JSString>> entries);

/// Triggers an instant browser file download on Flutter Web (WASM & JS).
Future<bool> triggerWebCsvDownload(String fileName, String csvContent) async {
  try {
    final bytes = Uint8List.fromList(utf8.encode(csvContent));
    final opts = _objectFromEntries(
      [
        ['type'.toJS, 'text/csv;charset=utf-8'.toJS].toJS,
      ].toJS,
    );
    final blob = _JsBlob([bytes.toJS].toJS, opts);
    final url = _createObjectUrl(blob);
    final anchor = _createElement('a')
      ..href = url
      ..download = fileName;
    anchor.click();
    Future<void>.delayed(const Duration(seconds: 1), () {
      try {
        _revokeObjectUrl(url);
      } catch (_) {}
    });
    return true;
  } catch (_) {
    return false;
  }
}
