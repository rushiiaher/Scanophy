import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

JSObject get _navigator => globalContext['navigator'] as JSObject;

/// Web Serial exists only in Chrome/Edge on desktop, served from localhost or https.
bool get serialSupported => _navigator.has('serial');

class Esp32Link {
  JSObject? _port, _reader, _writer;
  final _bytes = StreamController<List<int>>();
  final _out = StreamController<Map<String, dynamic>>.broadcast();

  Esp32Link() {
    _bytes.stream.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      try {
        final m = jsonDecode(line);
        if (m is Map<String, dynamic>) return _out.add(m);
      } on FormatException {
        // boot ROM chatter etc.
      }
      _out.add({'type': 'raw', 'line': line});
    });
  }

  Stream<Map<String, dynamic>> get messages => _out.stream;

  bool get connected => _port != null;

  /// Must be called from a user tap: the browser shows its port picker.
  Future<void> connect() async {
    final serial = _navigator['serial'] as JSObject;
    await _open(await serial.callMethod<JSPromise<JSObject>>('requestPort'.toJS).toDart);
  }

  /// Reopens a port the user already granted earlier (no picker, no tap needed). False if there is none.
  Future<bool> reconnect() async {
    if (connected) return true;
    if (!serialSupported) return false;
    final ports = (await (_navigator['serial'] as JSObject).callMethod<JSPromise<JSArray<JSObject>>>('getPorts'.toJS).toDart).toDart;
    if (ports.isEmpty) return false;
    try {
      await _open(ports.first);
      return true;
    } catch (_) {
      return false; // busy (e.g. Arduino serial monitor open)
    }
  }

  Future<void> _open(JSObject port) async {
    await port.callMethod<JSPromise>('open'.toJS, {'baudRate': 115200}.jsify()).toDart;
    _port = port;
    _writer = (port['writable'] as JSObject).callMethod<JSObject>('getWriter'.toJS);
    _reader = (port['readable'] as JSObject).callMethod<JSObject>('getReader'.toJS);
    _readLoop(_reader!);
  }

  Future<void> _readLoop(JSObject reader) async {
    try {
      while (true) {
        final r = await reader.callMethod<JSPromise<JSObject>>('read'.toJS).toDart;
        if ((r['done'] as JSBoolean).toDart) break;
        _bytes.add((r['value'] as JSUint8Array).toDart);
      }
    } catch (e) {
      _port = _reader = _writer = null;
      _out.add({'type': 'disconnected', 'reason': '$e'});
    }
  }

  Future<void> send(Map<String, dynamic> cmd) async {
    final w = _writer;
    if (w == null) return;
    final data = Uint8List.fromList(utf8.encode('${jsonEncode(cmd)}\n'));
    await w.callMethod<JSPromise>('write'.toJS, data.toJS).toDart;
  }

  Future<void> close() async {
    final port = _port, reader = _reader, writer = _writer;
    _port = _reader = _writer = null;
    try {
      if (reader != null) {
        await reader.callMethod<JSPromise>('cancel'.toJS).toDart;
        reader.callMethod('releaseLock'.toJS);
      }
      writer?.callMethod('releaseLock'.toJS);
      if (port != null) await port.callMethod<JSPromise>('close'.toJS).toDart;
    } catch (_) {
      // already unplugged
    }
  }
}

/// One link for the whole app: the kiosk flow and the sensor test screen share the open port.
final esp32 = Esp32Link();
