import 'dart:async';

import 'package:flutter/material.dart';

import 'main.dart';
import 'serial.dart';

/// Technician screen: connect to the ESP32 and run each sensor on its own, showing raw values.
class SensorTestScreen extends StatefulWidget {
  const SensorTestScreen({super.key});

  @override
  State<SensorTestScreen> createState() => _SensorTestScreenState();
}

const _sensors = {
  'weight': ('Weight (HX711)', Icons.monitor_weight_outlined, 3),
  'height': ('Height (VL53L1X)', Icons.height, 3),
  'spo2': ('SpO₂ & pulse (MAX30102)', Icons.fingerprint, 5),
  'temp': ('Temperature (MLX90614)', Icons.thermostat, 3),
  'ecg': ('ECG (AD8232)', Icons.monitor_heart_outlined, 10),
};

const _reasons = {
  'not_connected': 'sensor not detected',
  'poor_signal': 'poor signal, hold still and retry',
  'no_finger': 'no finger on sensor',
  'leads_off': 'ECG leads off, check electrodes',
};

class _SensorTestScreenState extends State<SensorTestScreen> {
  final _link = esp32;
  StreamSubscription? _sub;
  bool _connected = esp32.connected, _connecting = false;
  Map<String, dynamic>? _hello;
  String? _running, _error;
  final _status = <String, String>{};
  final _ecg = <double>[];
  final _log = <String>[];

  @override
  void initState() {
    super.initState();
    _sub = _link.messages.listen(_onMessage);
    if (_connected) _link.send({'cmd': 'hello'});
  }

  @override
  void dispose() {
    _sub?.cancel(); // the port stays open for the kiosk flow
    super.dispose();
  }

  void _onMessage(Map<String, dynamic> m) {
    if (m['type'] != 'ecg') {
      _log.add(m['type'] == 'raw' ? m['line'] : '$m');
      if (_log.length > 200) _log.removeAt(0);
    }
    final stage = m['stage'] as String?;
    setState(() {
      switch (m['type']) {
        case 'hello':
          _hello = m;
        case 'progress':
          _status[stage!] = 'Measuring… ${m['elapsed']}s';
        case 'ecg':
          _ecg.addAll([for (final v in m['samples']) (v as num).toDouble()]);
        case 'result':
          _running = null;
          final v = Map<String, dynamic>.from(m['values']);
          _status[stage!] = stage == 'ecg'
              ? '${_ecg.length} samples @ ${v['sample_rate']} Hz'
              : v.entries.map((e) => '${e.key}: ${e.value}').join('   ');
        case 'error':
          _running = null;
          if (stage != null && stage.isNotEmpty) _status[stage] = 'Error: ${_reasons[m['reason']] ?? m['reason']}';
        case 'disconnected':
          _connected = false;
          _running = null;
          _error = 'ESP32 disconnected (${m['reason']})';
      }
    });
  }

  Future<void> _connect() async {
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      await _link.connect();
      _connected = true;
      // Opening the port resets the ESP32; it sends hello at boot, ask again in case that was missed.
      Future.delayed(const Duration(milliseconds: 1500), () => _link.send({'cmd': 'hello'}));
    } catch (e) {
      _error = 'Could not open port: $e';
    }
    if (mounted) setState(() => _connecting = false);
  }

  Future<void> _disconnect() async {
    await _link.close();
    setState(() {
      _connected = false;
      _running = null;
      _hello = null;
    });
  }

  void _measure(String stage) {
    setState(() {
      _running = stage;
      _status[stage] = 'Starting…';
      if (stage == 'ecg') _ecg.clear();
    });
    _link.send({'cmd': 'measure', 'stage': stage, 'seconds': _sensors[stage]!.$3});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    final detected = (_hello?['sensors'] as Map?) ?? {};
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sensor test'),
        actions: [
          if (_connected)
            IconButton(tooltip: 'Re-detect sensors', icon: const Icon(Icons.refresh), onPressed: () => _link.send({'cmd': 'hello'})),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: ListTile(
                  leading: Icon(_connected ? Icons.usb : Icons.usb_off, color: _connected ? Colors.green : cs.outline),
                  title: Text(_connected ? 'ESP32 connected' : 'ESP32 not connected'),
                  subtitle: Text(
                    !serialSupported
                        ? 'USB serial needs Chrome or Edge on the PC (Android link not built yet).'
                        : _hello == null
                        ? (_connected ? 'Waiting for firmware hello…' : 'Plug the ESP32 in by USB, then Connect and pick its COM port.')
                        : 'Firmware ${_hello!['fw']}${_hello!['sim'] == true ? ' · SIMULATION build (fake values)' : ''}',
                  ),
                  trailing: _connected
                      ? OutlinedButton(onPressed: _disconnect, child: const Text('Disconnect'))
                      : FilledButton(
                          onPressed: serialSupported && !_connecting ? _connect : null,
                          child: Text(_connecting ? 'Opening…' : 'Connect'),
                        ),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(_error!, style: TextStyle(color: cs.error)),
                ),
              const SizedBox(height: 8),
              for (final MapEntry(key: id, value: (name, icon, secs)) in _sensors.entries)
                Card(
                  child: ListTile(
                    leading: Icon(icon, color: cs.primary),
                    title: Row(
                      children: [
                        Flexible(child: Text(name)),
                        const SizedBox(width: 8),
                        if (_hello != null)
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(detected[id] == true ? 'detected' : 'not detected'),
                            backgroundColor: detected[id] == true ? Colors.green.withValues(alpha: 0.15) : cs.errorContainer,
                          ),
                      ],
                    ),
                    subtitle: Text(_status[id] ?? '${secs}s test', style: t.bodyLarge),
                    trailing: _running == id
                        ? TextButton(onPressed: () => _link.send({'cmd': 'cancel'}), child: const Text('Cancel'))
                        : FilledButton.tonal(
                            onPressed: _connected && _running == null ? () => _measure(id) : null,
                            child: const Text('Test'),
                          ),
                  ),
                ),
              if (_ecg.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('ECG (last 3 s)', style: t.titleMedium),
                EcgView(_ecg.sublist(_ecg.length > 750 ? _ecg.length - 750 : 0)),
              ],
              const SizedBox(height: 8),
              ExpansionTile(
                title: const Text('Raw serial log'),
                children: [
                  Container(
                    height: 220,
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    color: cs.surfaceContainerHighest,
                    child: SingleChildScrollView(
                      reverse: true,
                      child: SelectableText(_log.join('\n'), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
