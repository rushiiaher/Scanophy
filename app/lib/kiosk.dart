import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'data.dart';
import 'main.dart';
import 'sensor_test.dart';
import 'serial.dart';

const _stageIcons = {
  Stage.weight: Icons.monitor_weight_outlined,
  Stage.height: Icons.height,
  Stage.spo2: Icons.fingerprint,
  Stage.temp: Icons.thermostat,
  Stage.bp: Icons.bloodtype_outlined,
  Stage.ecg: Icons.monitor_heart_outlined,
};

/// Stages read from the ESP32 when it is connected; the rest stay simulated until their sensors exist.
const _deviceStages = {Stage.spo2, Stage.temp, Stage.ecg};

const _deviceErrors = {
  'not_connected': 'Sensor not detected. Please call the staff.',
  'poor_signal': 'Poor signal. Keep still and try again.',
  'no_finger': 'No finger detected. Place your finger fully on the sensor.',
  'leads_off': 'ECG pads not touched. Hold both pads firmly.',
  'timeout': 'The sensor did not respond. Please try again.',
  'disconnected': 'Sensor unit disconnected. Please call the staff.',
};

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

/// Start screen: pairing QR for the patient app (polled every 2 s, replaced when it expires) or walk-in.
class _WelcomeScreenState extends State<WelcomeScreen> {
  String? _code, _qr, _error;
  Timer? _poll;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    esp32.reconnect().then((_) => mounted ? setState(() {}) : null);
    _resume();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _resume() {
    _code = null;
    _newCode();
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
  }

  Future<void> _newCode() async {
    try {
      final (code, qr) = await store.newPairing();
      if (!mounted) return;
      setState(() {
        _code = code;
        _qr = qr;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _check() async {
    final code = _code;
    if (code == null) return _newCode();
    if (_busy) return;
    _busy = true;
    try {
      final st = await store.pairingStatus(code);
      if (st.patient != null) {
        await _go(st.patient!);
      } else if (st.expired) {
        await _newCode();
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      _busy = false;
    }
  }

  Future<void> _go(Patient? p) async {
    _poll?.cancel();
    if (p != null) HapticFeedback.lightImpact(); // phone scanned: confirm on the kiosk side too
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => p == null ? const WalkInScreen() : ConsentScreen(p)));
    if (mounted) _resume();
  }

  Future<void> _connectSensors() async {
    try {
      if (!await esp32.reconnect()) await esp32.connect();
    } catch (e) {
      if (mounted) showError(context, 'Could not open the sensor port: $e');
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 860;
    final intro = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      children: [
        Icon(Icons.health_and_safety, size: 80, color: cs.primary),
        Text(
          'Scanophy',
          style: t.displayMedium?.copyWith(fontWeight: FontWeight.bold, color: cs.primary),
        ),
        const SizedBox(height: 8),
        Text(
          'Health check in about 3 minutes, then see the doctor',
          style: t.titleMedium,
          textAlign: wide ? TextAlign.start : TextAlign.center,
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: wide ? WrapAlignment.start : WrapAlignment.center,
          children: [for (final s in Stage.values) Chip(avatar: Icon(_stageIcons[s], size: 18), label: Text(s.title))],
        ),
        ListenableBuilder(
          listenable: store,
          builder: (_, _) => store.pending.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Chip(
                    avatar: const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: Text('${store.pending.length} session(s) waiting to sync'),
                  ),
                ),
        ),
      ],
    );
    final pairCard = Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Scan with the Scanophy app', style: t.titleLarge),
            const SizedBox(height: 4),
            Text('Your details fill in automatically', style: t.bodyMedium),
            const SizedBox(height: 16),
            SizedBox.square(
              dimension: 240,
              child: _qr == null
                  ? Center(child: _error == null ? const CircularProgressIndicator() : Icon(Icons.cloud_off, size: 64, color: cs.error))
                  : QrImageView(data: _qr!, backgroundColor: Colors.white),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: cs.error),
                textAlign: TextAlign.center,
              ),
            const SizedBox(height: 16),
            const Row(
              children: [
                Expanded(child: Divider()),
                Padding(padding: EdgeInsets.all(8), child: Text('or')),
                Expanded(child: Divider()),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18), textStyle: t.titleMedium),
              icon: const Icon(Icons.phone_android),
              label: const Text('No app? Continue with phone number'),
              onPressed: () => _go(null),
            ),
          ],
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: ListenableBuilder(listenable: store, builder: (_, _) => Text(store.settings.kioskName)),
        actions: [
          TextButton.icon(
            onPressed: serialSupported ? _connectSensors : null,
            icon: Icon(esp32.connected ? Icons.sensors : Icons.sensors_off, color: esp32.connected ? Colors.green : cs.outline),
            label: Text(esp32.connected ? 'Sensors on' : 'Simulated'),
          ),
          IconButton(
            tooltip: 'Sensor test',
            icon: const Icon(Icons.biotech_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SensorTestScreen())),
          ),
          IconButton(
            tooltip: 'Staff login',
            icon: const Icon(Icons.lock_outline),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const LoginScreen())),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: wide
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440), child: intro),
                    const SizedBox(width: 48),
                    ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: pairCard),
                  ],
                )
              : Column(
                  children: [
                    intro,
                    const SizedBox(height: 24),
                    ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: pairCard),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Patient form shared by the kiosk walk-in and the patient app sign-up.
class PatientForm extends StatefulWidget {
  const PatientForm({super.key, required this.submitLabel, required this.onSubmit, this.withPassword = false});
  final String submitLabel;
  final bool withPassword;
  final Future<void> Function(String phone, String name, DateTime dob, String gender, String password) onSubmit;

  @override
  State<PatientForm> createState() => _PatientFormState();
}

class _PatientFormState extends State<PatientForm> {
  final _form = GlobalKey<FormState>();
  final _phone = TextEditingController(), _name = TextEditingController(), _pass = TextEditingController();
  DateTime? _dob;
  String _gender = 'male';
  bool _busy = false;
  String? _error;

  Future<void> _pickDob() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime(1990),
      firstDate: DateTime(1900),
      lastDate: DateTime.now(),
      initialEntryMode: DatePickerEntryMode.input,
      helpText: 'Date of birth',
    );
    if (d != null) setState(() => _dob = d);
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    if (_dob == null) return setState(() => _error = 'Select your date of birth');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(_phone.text, _name.text, _dob!, _gender, _pass.text);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            maxLength: 10,
            decoration: const InputDecoration(labelText: 'Mobile number', prefixText: '+91 '),
            validator: (v) => RegExp(r'^[6-9]\d{9}$').hasMatch(v ?? '') ? null : 'Enter a valid 10-digit mobile number',
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Full name'),
            validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(16), alignment: Alignment.centerLeft),
            onPressed: _pickDob,
            icon: const Icon(Icons.cake_outlined),
            label: Text(_dob == null ? 'Date of birth' : 'Born ${_dob!.day}/${_dob!.month}/${_dob!.year}'),
          ),
          const SizedBox(height: 16),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'male', label: Text('Male'), icon: Icon(Icons.male)),
              ButtonSegment(value: 'female', label: Text('Female'), icon: Icon(Icons.female)),
              ButtonSegment(value: 'other', label: Text('Other')),
            ],
            selected: {_gender},
            onSelectionChanged: (s) => setState(() => _gender = s.first),
          ),
          if (widget.withPassword) ...[
            const SizedBox(height: 16),
            TextFormField(
              controller: _pass,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Create password (min 6)'),
              validator: (v) => (v ?? '').length < 6 ? 'At least 6 characters' : null,
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(_busy ? 'Please wait…' : widget.submitLabel, style: const TextStyle(fontSize: 18)),
            ),
          ),
        ],
      ),
    );
  }
}

class WalkInScreen extends StatelessWidget {
  const WalkInScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Your details')),
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: PatientForm(
            submitLabel: 'Continue',
            onSubmit: (phone, name, dob, gender, _) async {
              final r = await store.walkIn(phone, name, dob, gender);
              if (!context.mounted) return;
              Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ConsentScreen(r.patient)));
            },
          ),
        ),
      ),
    ),
  );
}

class ConsentScreen extends StatefulWidget {
  const ConsentScreen(this.patient, {super.key});
  final Patient patient;

  @override
  State<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends State<ConsentScreen> {
  bool _agree = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = widget.patient;
    return Scaffold(
      appBar: AppBar(title: const Text('Before we begin')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Hello, ${p.name}', style: t.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
                Text('${p.summary} · +91 ${p.phone}', style: t.titleMedium),
                const SizedBox(height: 4),
                const Text('Not you? Go back and scan again.'),
                const SizedBox(height: 24),
                CheckboxListTile(
                  value: _agree,
                  onChanged: (v) => setState(() => _agree = v!),
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'I consent to my health measurements and symptoms being recorded and shared with the doctor. '
                    'I understand the kiosk screening is not a medical diagnosis.',
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _agree
                      ? () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => MeasureScreen(patient: p)))
                      : null,
                  child: const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Continue', style: TextStyle(fontSize: 20)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _Status { ready, measuring, done, poorSignal }

class MeasureScreen extends StatefulWidget {
  const MeasureScreen({super.key, this.patient});
  final Patient? patient;

  @override
  State<MeasureScreen> createState() => _MeasureScreenState();
}

class _MeasureScreenState extends State<MeasureScreen> {
  final _sim = SensorSim(), _rng = Random();
  final _readings = <Vital, double>{};
  final _times = <Vital, DateTime>{}; // FR-7.4: per-vital acquisition time
  var _ecg = <double>[];
  int _i = 0, _elapsed = 0;
  _Status _status = _Status.ready;
  Map<Vital, double> _result = {};
  DateTime _resultAt = DateTime.now();
  Timer? _timer;
  StreamSubscription? _sub;
  String? _problem; // why the last attempt failed
  bool _usedDevice = false;

  Stage get _stage => Stage.values[_i];
  KioskSettings get _k => store.settings;
  bool get _device => esp32.connected && _deviceStages.contains(_stage);

  int get _duration => switch (_stage) {
    Stage.spo2 => _k.spo2Seconds,
    Stage.ecg => _k.ecgSeconds,
    Stage.bp => 8,
    _ => 3,
  };

  void _start() {
    _timer?.cancel();
    _sub?.cancel();
    setState(() {
      _status = _Status.measuring;
      _elapsed = 0;
      _problem = null;
      _usedDevice = _device;
      _ecg = _stage == Stage.ecg && !_usedDevice ? _sim.ecg(_duration, bpm: _readings[Vital.pulse] ?? 75) : [];
    });
    if (_usedDevice) return _startDevice();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (++_elapsed < _duration) return setState(() {});
      t.cancel();
      // ponytail: random poor-signal stand-in for the simulated stages (FR-3.3, FR-6.3).
      final poor = (_stage == Stage.spo2 || _stage == Stage.ecg) && _rng.nextDouble() < 0.15;
      _finish(poor ? null : _sim.read(_stage, _k), problem: poor ? 'poor_signal' : null);
    });
  }

  void _startDevice() {
    final stage = _stage;
    _sub = esp32.messages.listen((m) {
      if (m['type'] != 'ecg' && m['stage'] != null && m['stage'] != stage.name) return;
      switch (m['type']) {
        case 'progress':
          setState(() => _elapsed = min((m['elapsed'] as num).toInt(), _duration));
        case 'ecg':
          setState(() => _ecg.addAll([for (final v in m['samples']) (v as num).toDouble()]));
        case 'result':
          final v = Map<String, dynamic>.from(m['values']);
          _finish(switch (stage) {
            Stage.spo2 => {Vital.spo2: (v['spo2'] as num).toDouble(), Vital.pulse: (v['pulse'] as num).toDouble()},
            Stage.temp => {Vital.temp: (((v['temp_c'] as num) + _k.tempOffset) * 10).roundToDouble() / 10},
            _ => {},
          });
        case 'error':
          _finish(null, problem: m['reason'] as String?);
        case 'disconnected':
          _finish(null, problem: 'disconnected');
      }
    });
    esp32.send({'cmd': 'measure', 'stage': stage.name, 'seconds': _duration});
    _timer = Timer(Duration(seconds: _duration + 15), () => _finish(null, problem: 'timeout'));
  }

  void _finish(Map<Vital, double>? result, {String? problem}) {
    _timer?.cancel();
    _sub?.cancel();
    if (!mounted) return;
    setState(() {
      _status = result == null ? _Status.poorSignal : _Status.done;
      result == null ? HapticFeedback.heavyImpact() : HapticFeedback.lightImpact();
      _result = result ?? {};
      _problem = problem;
      _resultAt = DateTime.now();
    });
  }

  void _next({bool skip = false}) {
    _timer?.cancel();
    if (!skip) {
      _readings.addAll(_result);
      for (final v in _result.keys) {
        _times[v] = _resultAt;
      }
    }
    if (skip && _stage == Stage.ecg) _ecg = [];
    if (_i == Stage.values.length - 1) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => SymptomScreen(readings: _readings, times: _times, ecg: _ecg, patient: widget.patient),
        ),
      );
      return;
    }
    setState(() {
      _i++;
      _status = _Status.ready;
      _result = {};
    });
  }

  @override
  void dispose() {
    if (_status == _Status.measuring && _usedDevice) esp32.send({'cmd': 'cancel'});
    _timer?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    final n = Stage.values.length;
    return Scaffold(
      appBar: AppBar(
        title: Text('Step ${_i + 1} of $n · ${_stage.title}'),
        leading: IconButton(tooltip: 'Cancel session', icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
        actions: [
          if (_deviceStages.contains(_stage))
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Chip(label: Text(esp32.connected ? 'Live sensor' : 'Simulated')),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(6),
          child: LinearProgressIndicator(value: (_i + (_status == _Status.done ? 1 : 0)) / n, minHeight: 6),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              children: [
                Icon(_stageIcons[_stage], size: 96, color: cs.primary),
                const SizedBox(height: 16),
                Text(_stage.instruction, style: t.headlineSmall, textAlign: TextAlign.center),
                const SizedBox(height: 32),
                // States cross-fade (no jump); the key makes each state a distinct child.
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: Column(key: ValueKey(_status), children: _body(t, cs)),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              if (_k.allowSkip && _status != _Status.measuring)
                TextButton(onPressed: () => _next(skip: true), child: const Text('Skip this step')),
              const Spacer(),
              if (_status == _Status.done || _status == _Status.poorSignal)
                OutlinedButton.icon(onPressed: _start, icon: const Icon(Icons.refresh), label: const Text('Retry')),
              const SizedBox(width: 12),
              if (_status == _Status.done)
                FilledButton.icon(
                  onPressed: _next,
                  icon: const Icon(Icons.arrow_forward),
                  label: Text(_i == n - 1 ? 'Next: tell us how you feel' : 'Next'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _body(TextTheme t, ColorScheme cs) {
    switch (_status) {
      case _Status.ready:
        return [
          FilledButton.icon(
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20), textStyle: t.titleLarge),
            onPressed: _start,
            icon: const Icon(Icons.sensors),
            label: const Text("I'm ready — Start"),
          ),
        ];
      case _Status.measuring:
        final frac = _elapsed / _duration;
        // Simulated ECG is generated up front and revealed; a live one grows as samples arrive.
        final shown = _usedDevice ? _ecg.length : (_ecg.length * frac).round();
        return [
          if (_stage == Stage.ecg)
            EcgView(_ecg.isEmpty ? const [] : _ecg.sublist(max(0, shown - 750), max(1, shown)))
          else
            SizedBox(width: 120, height: 120, child: CircularProgressIndicator(value: frac, strokeWidth: 10)),
          const SizedBox(height: 16),
          Text('Measuring… ${_duration - _elapsed}s', style: t.titleLarge),
          const Text('Please stay still'),
        ];
      case _Status.poorSignal:
        return [
          Icon(Icons.warning_amber_rounded, size: 64, color: cs.error),
          Text(
            _deviceErrors[_problem] ?? 'Poor signal detected',
            style: t.titleLarge?.copyWith(color: cs.error),
            textAlign: TextAlign.center,
          ),
          const Text('Adjust your position, keep still, and tap Retry.'),
        ];
      case _Status.done:
        return [
          Icon(Icons.check_circle, size: 56, color: Colors.green.shade600),
          const SizedBox(height: 8),
          if (_stage == Stage.ecg) ...[
            EcgView(_ecg.sublist(0, min(_ecg.length, 1250))),
            Text('ECG captured (${_duration}s)', style: t.titleLarge),
          ] else
            Wrap(
              spacing: 32,
              children: [
                for (final e in _result.entries)
                  Column(
                    children: [
                      Text(e.key.label, style: t.titleMedium),
                      Text('${fmt(e.value)} ${e.key.unit}', style: t.displaySmall?.copyWith(fontWeight: FontWeight.bold)),
                    ],
                  ),
              ],
            ),
        ];
    }
  }
}

const _prompts = {
  'mr': 'तुम्हाला काय त्रास होत आहे? कृपया सांगा.',
  'hi': 'आपको क्या तकलीफ़ है? कृपया बताइए।',
  'en': 'What are you feeling? Please tell us your problem.',
};
const _locales = {'mr': 'mr-IN', 'hi': 'hi-IN', 'en': 'en-IN'};

/// Voice intake: the kiosk asks "what are you feeling?" and transcribes the answer, which the patient can edit.
class SymptomScreen extends StatefulWidget {
  const SymptomScreen({super.key, required this.readings, required this.times, required this.ecg, this.patient});
  final Map<Vital, double> readings;
  final Map<Vital, DateTime> times;
  final List<double> ecg;
  final Patient? patient;

  @override
  State<SymptomScreen> createState() => _SymptomScreenState();
}

class _SymptomScreenState extends State<SymptomScreen> {
  final _tts = FlutterTts(), _stt = SpeechToText();
  final _text = TextEditingController();
  String _lang = 'mr';
  bool _sttReady = false, _listening = false;
  String _before = ''; // text typed/recognised before the current recording
  String? _sttError;

  @override
  void initState() {
    super.initState();
    _stt
        .initialize(
          onStatus: (s) => mounted ? setState(() => _listening = s == 'listening') : null,
          onError: (e) => mounted
              ? setState(() {
                  _listening = false;
                  _sttError = 'Voice error: ${e.errorMsg}. You can type instead.';
                })
              : null,
        )
        .then((ok) => mounted ? setState(() => _sttReady = ok) : null, onError: (_) {});
    _ask();
  }

  @override
  void dispose() {
    _tts.stop();
    _stt.cancel();
    super.dispose();
  }

  Future<void> _ask() async {
    await _tts.stop();
    // Windows/Chrome often has no Marathi voice: say it in Hindi then, while the screen shows Marathi.
    var lang = _lang;
    if (await _tts.isLanguageAvailable(_locales[lang]!) != true) lang = lang == 'mr' ? 'hi' : 'en';
    await _tts.setLanguage(_locales[lang]!);
    await _tts.setSpeechRate(0.45);
    await _tts.speak(_prompts[lang]!);
  }

  Future<void> _toggleMic() async {
    if (_listening) return _stt.stop();
    await _tts.stop();
    _before = _text.text.trim();
    setState(() => _sttError = null);
    await _stt.listen(
      onResult: (r) => setState(() => _text.text = [_before, r.recognizedWords].where((s) => s.isNotEmpty).join(' ')),
      listenOptions: SpeechListenOptions(localeId: _locales[_lang], listenMode: ListenMode.dictation, pauseFor: const Duration(seconds: 5)),
    );
  }

  void _submit() {
    _stt.cancel();
    _tts.stop();
    final text = _text.text.trim();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => ProcessingScreen(
          readings: widget.readings,
          times: widget.times,
          ecg: widget.ecg,
          patient: widget.patient,
          symptoms: text.isEmpty ? null : text,
          language: text.isEmpty ? null : _lang,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('How are you feeling?')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<String>(
                  segments: [
                    for (final e in languages.entries)
                      ButtonSegment(
                        value: e.key,
                        label: Text(e.value, style: t.titleMedium),
                      ),
                  ],
                  selected: {_lang},
                  onSelectionChanged: (s) {
                    setState(() => _lang = s.first);
                    _ask();
                  },
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: Text(_prompts[_lang]!, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
                    ),
                    IconButton(tooltip: 'Say it again', onPressed: _ask, icon: const Icon(Icons.volume_up)),
                  ],
                ),
                const SizedBox(height: 24),
                Center(
                  child: SizedBox.square(
                    dimension: 120,
                    child: FilledButton(
                      style: FilledButton.styleFrom(shape: const CircleBorder(), backgroundColor: _listening ? cs.error : cs.primary),
                      onPressed: _sttReady ? _toggleMic : null,
                      child: Icon(_listening ? Icons.stop : Icons.mic, size: 56),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  !_sttReady
                      ? 'Voice input not available here. Please type.'
                      : _listening
                      ? 'Listening… tap to stop'
                      : 'Tap the microphone and speak',
                  textAlign: TextAlign.center,
                  style: t.titleMedium,
                ),
                if (_sttError != null)
                  Text(
                    _sttError!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: cs.error),
                  ),
                const SizedBox(height: 16),
                TextField(
                  controller: _text,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 2000,
                  style: t.titleMedium,
                  decoration: const InputDecoration(hintText: 'Your words appear here. You can also type or correct them.'),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              TextButton(onPressed: _submit, child: const Text('Skip')),
              const Spacer(),
              FilledButton.icon(
                onPressed: _submit,
                icon: const Icon(Icons.send),
                label: const Padding(padding: EdgeInsets.all(8), child: Text('Send to doctor')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ProcessingScreen extends StatefulWidget {
  const ProcessingScreen({
    super.key,
    required this.readings,
    required this.times,
    required this.ecg,
    this.patient,
    this.symptoms,
    this.language,
  });
  final Map<Vital, double> readings;
  final Map<Vital, DateTime> times;
  final List<double> ecg;
  final Patient? patient;
  final String? symptoms, language;

  @override
  State<ProcessingScreen> createState() => _ProcessingScreenState();
}

class _ProcessingScreenState extends State<ProcessingScreen> {
  @override
  void initState() {
    super.initState();
    _submit();
  }

  Future<void> _submit() async {
    Session s;
    try {
      s = await store.submit(
        readings: widget.readings,
        times: widget.times,
        ecg: widget.ecg,
        patient: widget.patient,
        symptoms: widget.symptoms,
        language: widget.language,
      );
    } on ApiException catch (e) {
      // Server rejected the data: still give the user their locally scored report.
      debugPrint('Session upload rejected: $e');
      s = Session(at: DateTime.now(), readings: widget.readings, ecg: widget.ecg, patient: widget.patient);
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ReportScreen(s, ecg: widget.ecg)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 24),
          Text('Sending your results to the doctor…', style: Theme.of(context).textTheme.headlineSmall),
        ],
      ),
    ),
  );
}

class ReportScreen extends StatefulWidget {
  const ReportScreen(this.s, {super.key, this.ecg = const []});
  final Session s;
  final List<double> ecg;

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  // A kiosk must not leave one patient's report on screen for the next person.
  late final Timer _idle;

  void _done() {
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  void initState() {
    super.initState();
    _idle = Timer(const Duration(seconds: 90), _done);
  }

  @override
  void dispose() {
    _idle.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    final s = widget.s;
    return Scaffold(
      appBar: AppBar(title: Text('Your Screening Report · ${s.label}'), automaticallyImplyLeading: false),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (s.tokenNo != null)
              Card(
                color: cs.primaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Text(
                        'Token\n#${s.tokenNo}',
                        style: t.displaySmall?.copyWith(fontWeight: FontWeight.bold, color: cs.onPrimaryContainer),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: Text(
                          'Please take a seat. The doctor will call your token number.',
                          style: t.titleLarge?.copyWith(color: cs.onPrimaryContainer),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Row(children: [RiskChip(s.risk, large: true), const Spacer(), Text(fmtDate(s.at))]),
            const SizedBox(height: 16),
            VitalsGrid(s),
            if (s.id == null) ...[
              const SizedBox(height: 16),
              const Card(
                child: ListTile(
                  leading: Icon(Icons.cloud_off),
                  title: Text('Offline report'),
                  subtitle: Text('Saved on this kiosk and will upload automatically. Please tell the staff your name.'),
                ),
              ),
            ],
            if (widget.ecg.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('ECG (first 5 s)', style: t.titleMedium),
              EcgView(widget.ecg.sublist(0, min(widget.ecg.length, 1250))),
            ],
            const SizedBox(height: 16),
            Text('Recommendations', style: t.titleMedium),
            for (final r in s.recommendations) ListTile(leading: const Icon(Icons.tips_and_updates_outlined), title: Text(r), dense: true),
            const SizedBox(height: 8),
            Card(
              color: cs.errorContainer,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(Icons.info_outline),
                    SizedBox(width: 8),
                    Expanded(child: Text(disclaimer)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Spacer(),
              FilledButton.icon(icon: const Icon(Icons.done), label: const Text('Done'), onPressed: _done),
            ],
          ),
        ),
      ),
    );
  }
}
