import 'dart:async';

// ponytail: Android USB-OTG serial not wired yet; add usb_serial package here when testing on the phone.
const serialSupported = false;

class Esp32Link {
  Stream<Map<String, dynamic>> get messages => const Stream.empty();
  bool get connected => false;
  Future<bool> reconnect() async => false;
  Future<void> connect() => throw UnsupportedError('USB serial works only in Chrome/Edge for now');
  Future<void> send(Map<String, dynamic> cmd) async {}
  Future<void> close() async {}
}

final esp32 = Esp32Link();
