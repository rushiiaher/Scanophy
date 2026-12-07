import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'data.dart';
import 'kiosk.dart' show PatientForm;
import 'main.dart';
import 'pdf.dart';

/// Patient app entry: login/register until signed in, then the visits home.
class PatientRoot extends StatelessWidget {
  const PatientRoot({super.key});

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: store, builder: (_, _) => store.patientLoggedIn ? const PatientHome() : const PatientAuthScreen());
}

class PatientAuthScreen extends StatefulWidget {
  const PatientAuthScreen({super.key});

  @override
  State<PatientAuthScreen> createState() => _PatientAuthScreenState();
}

class _PatientAuthScreenState extends State<PatientAuthScreen> {
  final _phone = TextEditingController(), _pass = TextEditingController();
  bool _register = false, _busy = false;
  String? _error;

  Future<void> _login() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await store.patientLogin(_phone.text, _pass.text);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        actions: [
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
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.health_and_safety, size: 72, color: cs.primary),
                Text(
                  'Scanophy',
                  textAlign: TextAlign.center,
                  style: t.headlineLarge?.copyWith(fontWeight: FontWeight.bold, color: cs.primary),
                ),
                const SizedBox(height: 4),
                Text('Your health checks and prescriptions', textAlign: TextAlign.center, style: t.titleMedium),
                const SizedBox(height: 24),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Log in')),
                    ButtonSegment(value: true, label: Text('Create account')),
                  ],
                  selected: {_register},
                  onSelectionChanged: (s) => setState(() {
                    _register = s.first;
                    _error = null;
                  }),
                ),
                const SizedBox(height: 24),
                if (_register)
                  PatientForm(
                    submitLabel: 'Create account',
                    withPassword: true,
                    onSubmit: (phone, name, dob, gender, password) => store.patientRegister(phone, name, dob, gender, password),
                  )
                else ...[
                  TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    maxLength: 10,
                    decoration: const InputDecoration(labelText: 'Mobile number', prefixText: '+91 '),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _pass,
                    obscureText: true,
                    onSubmitted: (_) => _login(),
                    decoration: InputDecoration(labelText: 'Password', errorText: _error),
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _busy ? null : _login,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(_busy ? 'Signing in…' : 'Log in', style: const TextStyle(fontSize: 18)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PatientHome extends StatefulWidget {
  const PatientHome({super.key});

  @override
  State<PatientHome> createState() => _PatientHomeState();
}

class _PatientHomeState extends State<PatientHome> {
  int _v = 0;

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _ScanScreen()));
    if (code == null || !mounted) return;
    try {
      await store.pairKiosk(code);
      HapticFeedback.mediumImpact();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.check_circle, color: Colors.green, size: 48),
          title: const Text('Connected to the kiosk'),
          content: const Text('Your details are now on the kiosk screen. Follow the instructions there.'),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    final p = store.patient;
    return Scaffold(
      appBar: AppBar(
        title: Text('Hi, ${p?.name?.split(' ').first ?? ''}'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => setState(() => _v++)),
          IconButton(tooltip: 'Log out', icon: const Icon(Icons.logout), onPressed: store.patientLogout),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => setState(() => _v++),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: cs.primaryContainer,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _scan,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Icon(Icons.qr_code_scanner, size: 48, color: cs.onPrimaryContainer),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Scan kiosk QR',
                              style: t.titleLarge?.copyWith(color: cs.onPrimaryContainer, fontWeight: FontWeight.bold),
                            ),
                            Text('Start a health check at the Scanophy kiosk', style: TextStyle(color: cs.onPrimaryContainer)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            Text('My visits', style: t.titleLarge),
            const SizedBox(height: 8),
            AsyncView(
              key: ValueKey(_v),
              load: store.visits,
              builder: (context, visits, _) => Column(
                children: [
                  if (visits.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Text('No visits yet')),
                  for (final v in visits)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: riskColor(v.risk).withValues(alpha: 0.15),
                          child: Icon(
                            v.consultation != null ? Icons.medical_services_outlined : Icons.monitor_heart_outlined,
                            color: riskColor(v.risk),
                          ),
                        ),
                        title: Text(v.consultation?['diagnosis'] ?? (v.status == 'done' ? 'Health screening' : 'Waiting for the doctor')),
                        subtitle: Text('${fmtDate(v.at)}${v.tokenNo == null ? '' : ' · Token #${v.tokenNo}'}'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => VisitScreen(v.id!))),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScanScreen extends StatefulWidget {
  const _ScanScreen();

  @override
  State<_ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<_ScanScreen> {
  bool _done = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan the kiosk QR')),
    body: MobileScanner(
      onDetect: (capture) {
        for (final b in capture.barcodes) {
          final raw = b.rawValue ?? '';
          if (!_done && raw.startsWith('scanophy:pair:')) {
            _done = true;
            Navigator.of(context).pop(raw.substring('scanophy:pair:'.length));
            return;
          }
        }
      },
    ),
  );
}

class VisitScreen extends StatelessWidget {
  const VisitScreen(this.id, {super.key});
  final int id;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Visit')),
      body: AsyncView(
        load: () => store.visit(id),
        builder: (context, s, _) {
          final c = s.consultation;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(children: [RiskChip(s.risk), const Spacer(), Text(fmtDate(s.at))]),
              if (c != null) ...[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Diagnosis', style: t.labelLarge),
                        Text('${c['diagnosis']}', style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                        Text('by ${c['doctor'] ?? 'doctor'}'),
                        const Divider(height: 24),
                        Text('Medicines', style: t.titleMedium),
                        for (final i in c['items'])
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.medication_outlined),
                            title: Text('${i['medicine']['name']} ${i['medicine']['strength']}'),
                            subtitle: Text('${i['dose']} for ${i['days']} days ${i['instructions'] ?? ''}'),
                          ),
                        if ((c['items'] as List).isEmpty) const Text('None'),
                        if ((c['tests'] as List).isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text('Tests: ${(c['tests'] as List).join(', ')}'),
                        ],
                        if (c['follow_up'] != null) Text('Follow-up: ${c['follow_up']}'),
                        if ('${c['notes'] ?? ''}'.isNotEmpty) ...[const SizedBox(height: 8), Text('Advice: ${c['notes']}')],
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: () => printPrescription(s, c),
                          icon: const Icon(Icons.picture_as_pdf_outlined),
                          label: const Text('Prescription PDF'),
                        ),
                      ],
                    ),
                  ),
                ),
              ] else
                const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('The doctor has not finalised this visit yet.')),
              if (s.symptoms != null) ...[
                Text('What you told the kiosk', style: t.titleMedium),
                Text(s.symptoms!),
                const SizedBox(height: 16),
              ],
              Text('Vitals', style: t.titleMedium),
              const SizedBox(height: 8),
              VitalsGrid(s),
              if (s.ecg.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('ECG', style: t.titleMedium),
                EcgView(s.ecg.length > 1250 ? s.ecg.sublist(0, 1250) : s.ecg),
              ],
              const SizedBox(height: 16),
              Text('Kiosk recommendations', style: t.titleMedium),
              for (final r in s.recommendations)
                ListTile(dense: true, leading: const Icon(Icons.tips_and_updates_outlined), title: Text(r)),
              const Text(disclaimer, style: TextStyle(fontStyle: FontStyle.italic)),
            ],
          );
        },
      ),
    );
  }
}
