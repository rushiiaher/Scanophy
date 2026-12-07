import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin.dart';
import 'data.dart';
import 'doctor.dart';
import 'kiosk.dart';
import 'patient.dart';
import 'sensor_test.dart';
import 'theme.dart';

/// `flutter build apk --dart-define=APP=patient --dart-define=SERVER=http://192.168.x.x:8000` builds the patient app.
const patientApp = String.fromEnvironment('APP') == 'patient';
const _defaultServer = String.fromEnvironment('SERVER');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await store.init();
  if (patientApp) {
    if (store.baseUrl == null && _defaultServer.isNotEmpty) store.baseUrl = _defaultServer;
    if (store.baseUrl != null) await store.restorePatient();
  }
  runApp(const ScanophyApp());
}

class ScanophyApp extends StatelessWidget {
  const ScanophyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: patientApp ? 'Scanophy Patient' : 'Scanophy',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      highContrastTheme: buildTheme(Brightness.light, highContrast: true),
      highContrastDarkTheme: buildTheme(Brightness.dark, highContrast: true),
      home: const Home(),
    );
  }
}

/// Unconfigured → setup; kiosk device → public kiosk flow; otherwise a staff-only device → login.
class Home extends StatelessWidget {
  const Home({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (_, _) => store.baseUrl == null
        ? const SetupScreen()
        : patientApp
        ? const PatientRoot()
        : store.isKiosk
        ? const WelcomeScreen()
        : const LoginScreen(),
  );
}

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  late final _url = TextEditingController(text: store.baseUrl ?? 'http://localhost:8000');
  late final _key = TextEditingController(text: store.kioskKey ?? '');
  String? _error;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await store.configure(_url.text, _key.text);
      if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Device setup'),
        actions: [
          IconButton(
            tooltip: 'Sensor test',
            icon: const Icon(Icons.sensors),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SensorTestScreen())),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'Server URL', helperText: 'e.g. http://192.168.1.10:8000'),
                ),
                if (!patientApp) ...[
                  const SizedBox(height: 16),
                  TextField(
                    controller: _key,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Kiosk API key (kiosk devices only)',
                      helperText: 'Leave empty on a doctor/admin device',
                    ),
                  ),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: Padding(padding: const EdgeInsets.all(12), child: Text(_busy ? 'Checking…' : 'Save')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _user = TextEditingController(), _pass = TextEditingController();
  String? _error;
  bool _hide = true, _busy = false;

  Future<void> _submit() async {
    setState(() => _busy = true);
    try {
      final s = await store.login(_user.text, _pass.text);
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => s.role == Role.doctor ? const DoctorDashboard() : const AdminDashboard()),
        (_) => false,
      );
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Staff Login'),
        actions: [
          IconButton(
            tooltip: 'Sensor test',
            icon: const Icon(Icons.sensors),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SensorTestScreen())),
          ),
          // Only on staff devices: on a kiosk, repointing the server requires an admin login.
          if (!store.isKiosk)
            IconButton(
              tooltip: 'Server settings',
              icon: const Icon(Icons.settings_ethernet),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SetupScreen())),
            ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.admin_panel_settings_outlined, size: 64, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 8),
                Text('Doctor / Super Admin', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 24),
                TextField(
                  controller: _user,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Username'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pass,
                  obscureText: _hide,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: 'Password',
                    errorText: _error,
                    suffixIcon: IconButton(
                      tooltip: _hide ? 'Show password' : 'Hide password',
                      icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _hide = !_hide),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: Padding(padding: const EdgeInsets.all(12), child: Text(_busy ? 'Signing in…' : 'Login')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

void logout(BuildContext context) {
  store.logout();
  Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const Home()), (_) => false);
}

/// Loads data with a spinner; shows errors with Retry (or Log in again on an expired session).
class AsyncView<T> extends StatefulWidget {
  const AsyncView({super.key, required this.load, required this.builder});
  final Future<T> Function() load;
  final Widget Function(BuildContext context, T data, VoidCallback reload) builder;

  @override
  State<AsyncView<T>> createState() => _AsyncViewState<T>();
}

class _AsyncViewState<T> extends State<AsyncView<T>> {
  late Future<T> _f = widget.load();

  void _reload() => setState(() => _f = widget.load());

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: _f,
    builder: (context, snap) {
      if (snap.hasError) {
        final e = snap.error;
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_off, size: 48, color: Theme.of(context).colorScheme.error),
                const SizedBox(height: 8),
                Text('$e', textAlign: TextAlign.center),
                const SizedBox(height: 12),
                e is ApiException && e.status == 401
                    ? FilledButton(onPressed: () => logout(context), child: const Text('Log in again'))
                    : FilledButton(onPressed: _reload, child: const Text('Retry')),
              ],
            ),
          ),
        );
      }
      if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
      return widget.builder(context, snap.data as T, _reload);
    },
  );
}

void showError(BuildContext context, Object e) {
  HapticFeedback.heavyImpact(); // error feedback fires with the message, same frame
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
}

// ---- Shared widgets ----

const disclaimer = 'Screening result only — not a medical diagnosis. Consult a qualified doctor.';

Color riskColor(Risk r) => switch (r) {
  Risk.low => systemGreen.$1,
  Risk.moderate => systemOrange.$1,
  Risk.high => systemRed.$1,
};

class RiskChip extends StatelessWidget {
  const RiskChip(this.risk, {super.key, this.large = false});
  final Risk risk;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final c = riskColor(risk);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: large ? 14 : 10, vertical: large ? 7 : 4),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(100)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: large ? 9 : 7,
            height: large ? 9 : 7,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
          SizedBox(width: large ? 8 : 6),
          Text(
            '${risk.name[0].toUpperCase()}${risk.name.substring(1)} risk',
            style: TextStyle(color: c, fontWeight: FontWeight.w600, fontSize: large ? 16 : 12, letterSpacing: large ? -0.1 : 0),
          ),
        ],
      ),
    );
  }
}

String fmt(double x) => x == x.roundToDouble() ? x.toStringAsFixed(0) : x.toStringAsFixed(1);

String fmtDate(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  d = d.toLocal();
  return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
}

/// Grid of vital tiles for a session (BP shown combined, BMI derived).
class VitalsGrid extends StatelessWidget {
  const VitalsGrid(this.s, {super.key});
  final Session s;

  @override
  Widget build(BuildContext context) {
    final r = s.readings;
    final tiles = <(String, String, String)>[
      for (final v in [Vital.weight, Vital.height, Vital.spo2, Vital.pulse, Vital.temp])
        (v.label, r[v] == null ? '—' : fmt(r[v]!), r[v] == null ? 'skipped' : v.unit),
      ('BMI', s.bmi?.toStringAsFixed(1) ?? '—', s.bmi == null ? 'n/a' : 'kg/m²'),
      (
        'Blood Pressure',
        r[Vital.sys] == null ? '—' : '${fmt(r[Vital.sys]!)}/${fmt(r[Vital.dia]!)}',
        r[Vital.sys] == null ? 'skipped' : 'mmHg',
      ),
    ];
    final t = Theme.of(context).textTheme;
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final (label, value, unit) in tiles)
          SizedBox(
            width: 150,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: t.labelMedium),
                    Text(value, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                    Text(unit, style: t.bodySmall),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class EcgView extends StatelessWidget {
  const EcgView(this.samples, {super.key, this.height = 140});
  final List<double> samples;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: CustomPaint(painter: _EcgPainter(samples, Theme.of(context).colorScheme)),
  );
}

class _EcgPainter extends CustomPainter {
  _EcgPainter(this.s, this.cs);
  final List<double> s;
  final ColorScheme cs;

  @override
  void paint(Canvas c, Size size) {
    final grid = Paint()..color = cs.error.withValues(alpha: 0.12);
    for (var x = 0.0; x < size.width; x += 20) {
      c.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += 20) {
      c.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (s.length < 2) return;
    // Autoscale: simulated traces are ~-0.3..1, real AD8232 traces are raw ADC counts.
    final lo = s.reduce(min), span = max(s.reduce(max) - lo, 1e-6);
    final p = Path();
    for (var i = 0; i < s.length; i++) {
      final x = i / (s.length - 1) * size.width;
      final y = size.height * (0.9 - (s[i] - lo) / span * 0.8);
      i == 0 ? p.moveTo(x, y) : p.lineTo(x, y);
    }
    c.drawPath(
      p,
      Paint()
        ..color = cs.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_EcgPainter o) => o.s != s;
}

class StatCard extends StatelessWidget {
  const StatCard(this.label, this.value, this.icon, {super.key, this.color});
  final String label, value;
  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SizedBox(
      width: 200,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(icon, size: 32, color: color ?? Theme.of(context).colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(value, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                    Text(label, style: t.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
