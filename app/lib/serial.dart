// ESP32 JSON-lines link (see firmware/src/main.cpp for the protocol).
// Web: Chrome/Edge Web Serial. Android: USB-OTG link not built yet.
export 'serial_stub.dart' if (dart.library.js_interop) 'serial_web.dart';
