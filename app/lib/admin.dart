import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'data.dart';
import 'main.dart';

class AdminDashboard extends StatefulWidget {
  const AdminDashboard({super.key});

  @override
  State<AdminDashboard> createState() => _AdminDashboardState();
}

class _AdminDashboardState extends State<AdminDashboard> {
  int _tab = 0;
  static const _tabs = [
    (Icons.dashboard_outlined, 'Overview'),
    (Icons.group_outlined, 'Staff'),
    (Icons.tune, 'Kiosks'),
    (Icons.medication_outlined, 'Medicines'),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final page = switch (_tab) {
      0 => const _Overview(),
      1 => const _StaffPage(),
      2 => const _KiosksPage(),
      _ => const _MedicinesPage(),
    };
    return Scaffold(
      appBar: AppBar(
        title: Text('Super Admin · ${store.current?.name ?? ''}'),
        actions: [
          if (store.isKiosk)
            IconButton(
              tooltip: 'This device: server & kiosk key',
              icon: const Icon(Icons.settings_ethernet),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SetupScreen())),
            ),
          IconButton(tooltip: 'Logout', icon: const Icon(Icons.logout), onPressed: () => logout(context)),
        ],
      ),
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _tab,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (i) => setState(() => _tab = i),
                  destinations: [for (final (i, l) in _tabs) NavigationRailDestination(icon: Icon(i), label: Text(l))],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: page),
              ],
            )
          : page,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              destinations: [for (final (i, l) in _tabs) NavigationDestination(icon: Icon(i), label: l)],
            ),
    );
  }
}

bool _online(String? lastSeen) => lastSeen != null && DateTime.now().difference(DateTime.parse(lastSeen)) < const Duration(minutes: 3);

class _Overview extends StatelessWidget {
  const _Overview();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AsyncView(
      load: store.overview,
      builder: (context, o, reload) {
        final total = o['sessions'] as int, identified = o['identified'] as int;
        final risk = Map<String, dynamic>.from(o['risk']);
        final kiosks = List<Map<String, dynamic>>.from(o['kiosks']);
        final online = kiosks.where((k) => _online(k['last_seen'])).length;
        final recent = [for (final s in o['recent']) Session.fromJson(s)];
        return RefreshIndicator(
          onRefresh: () async => reload(),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  StatCard('Total sessions', '$total', Icons.assignment_outlined),
                  StatCard('Today', '${o['today']}', Icons.today_outlined),
                  StatCard('Identified / anonymous', '$identified / ${total - identified}', Icons.badge_outlined),
                  StatCard('High risk', '${risk['high']}', Icons.warning_amber, color: Colors.red),
                  StatCard('Active staff', '${o['active_staff']}', Icons.group_outlined),
                  StatCard(
                    'Kiosks online',
                    '$online / ${kiosks.length}',
                    online > 0 ? Icons.wifi : Icons.wifi_off,
                    color: online > 0 ? Colors.green : Colors.grey,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Text('Risk distribution', style: t.titleMedium),
              const SizedBox(height: 8),
              for (final r in Risk.values)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(width: 90, child: Text(r.name[0].toUpperCase() + r.name.substring(1))),
                      Expanded(
                        child: LinearProgressIndicator(
                          value: total == 0 ? 0 : risk[r.name] / total,
                          minHeight: 14,
                          color: riskColor(r),
                          borderRadius: BorderRadius.circular(7),
                        ),
                      ),
                      SizedBox(width: 40, child: Text('${risk[r.name]}', textAlign: TextAlign.end)),
                    ],
                  ),
                ),
              const SizedBox(height: 24),
              Text('Recent sessions', style: t.titleMedium),
              if (recent.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No sessions yet')),
              for (final s in recent)
                ListTile(
                  dense: true,
                  leading: Icon(s.patient?.phone == null ? Icons.person_off_outlined : Icons.person_outline),
                  // Server masks the number: owner sees activity, not patient identity.
                  title: Text('${s.label} · ${s.patient?.phone == null ? 'Anonymous' : '+91 ${s.patient!.phone}'}'),
                  subtitle: Text(fmtDate(s.at)),
                  trailing: RiskChip(s.risk),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _StaffPage extends StatefulWidget {
  const _StaffPage();

  @override
  State<_StaffPage> createState() => _StaffPageState();
}

class _StaffPageState extends State<_StaffPage> {
  int _v = 0;

  void _reload() => setState(() => _v++);

  Future<void> _act(Future<void> Function() f) async {
    try {
      await f();
      _reload();
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          if (await showDialog<bool>(context: context, builder: (_) => const _AddStaffDialog()) == true) _reload();
        },
        icon: const Icon(Icons.person_add),
        label: const Text('Add staff'),
      ),
      body: AsyncView(
        key: ValueKey(_v),
        load: store.staffList,
        builder: (context, staff, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
          children: [
            for (final s in staff)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: Icon(s.role == Role.doctor ? Icons.medical_services_outlined : Icons.shield_outlined),
                  title: Text(s.name),
                  subtitle: Text('@${s.username} · ${s.role.label}${s.active ? '' : ' · disabled'}'),
                  trailing: s.id == store.current?.id
                      ? const Chip(label: Text('You'))
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(value: s.active, onChanged: (v) => _act(() => store.updateStaff(s.id, {'active': v}))),
                            IconButton(
                              tooltip: 'Remove',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () async {
                                final ok = await showDialog<bool>(
                                  context: context,
                                  builder: (c) => AlertDialog(
                                    title: Text('Remove ${s.name}?'),
                                    content: const Text('They will no longer be able to log in. This cannot be undone.'),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                                      FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
                                    ],
                                  ),
                                );
                                if (ok == true) _act(() => store.deleteStaff(s.id));
                              },
                            ),
                          ],
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AddStaffDialog extends StatefulWidget {
  const _AddStaffDialog();

  @override
  State<_AddStaffDialog> createState() => _AddStaffDialogState();
}

class _AddStaffDialogState extends State<_AddStaffDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController(), _user = TextEditingController(), _pass = TextEditingController();
  Role _role = Role.doctor;
  String? _error;
  bool _busy = false;

  String? _required(String? v) => v == null || v.trim().isEmpty ? 'Required' : null;

  Future<void> _add() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      await store.addStaff(_name.text.trim(), _user.text.trim(), _pass.text, _role);
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      setState(() {
        _error = e.message;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add staff account'),
      content: Form(
        key: _form,
        child: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Full name'),
                validator: _required,
              ),
              TextFormField(
                controller: _user,
                decoration: const InputDecoration(labelText: 'Username'),
                validator: (v) => RegExp(r'^[a-z0-9_.]{3,50}$').hasMatch(v!.trim()) ? null : '3+ lowercase letters, digits, _ or .',
              ),
              TextFormField(
                controller: _pass,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password'),
                validator: (v) => (v ?? '').length < 8 ? 'At least 8 characters' : null,
              ),
              const SizedBox(height: 12),
              SegmentedButton<Role>(
                segments: [for (final r in Role.values) ButtonSegment(value: r, label: Text(r.label))],
                selected: {_role},
                onSelectionChanged: (s) => setState(() => _role = s.first),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _add, child: const Text('Add')),
      ],
    );
  }
}

class _KiosksPage extends StatefulWidget {
  const _KiosksPage();

  @override
  State<_KiosksPage> createState() => _KiosksPageState();
}

class _KiosksPageState extends State<_KiosksPage> {
  int _v = 0;
  int? _selected;

  Future<void> _addKiosk() async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Register kiosk'),
        content: TextField(
          controller: name,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Kiosk name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty || !mounted) return;
    try {
      final key = await store.addKiosk(name.text.trim());
      if (!mounted) return;
      setState(() => _v++);
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Kiosk API key'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Enter this in the kiosk device setup. It is shown only once.'),
              const SizedBox(height: 12),
              SelectableText(key, style: const TextStyle(fontFamily: 'monospace')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(text: key)),
              child: const Text('Copy'),
            ),
            FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
          ],
        ),
      );
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addKiosk,
        icon: const Icon(Icons.add),
        label: const Text('Register kiosk'),
      ),
      body: AsyncView(
        key: ValueKey(_v),
        load: store.kiosks,
        builder: (context, kiosks, _) {
          if (kiosks.isEmpty) return const Center(child: Text('No kiosks registered'));
          final k = kiosks.firstWhere((k) => k['id'] == _selected, orElse: () => kiosks.first);
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<int>(
                        initialValue: k['id'],
                        decoration: const InputDecoration(labelText: 'Kiosk'),
                        items: [
                          for (final x in kiosks)
                            DropdownMenuItem(
                              value: x['id'] as int,
                              child: Row(
                                children: [
                                  Icon(Icons.circle, size: 10, color: _online(x['last_seen']) ? Colors.green : Colors.grey),
                                  const SizedBox(width: 8),
                                  Text(x['name']),
                                ],
                              ),
                            ),
                        ],
                        onChanged: (id) => setState(() => _selected = id),
                      ),
                      const SizedBox(height: 8),
                      Text(k['last_seen'] == null ? 'Never connected' : 'Last seen ${fmtDate(DateTime.parse(k['last_seen']))}'),
                      const SizedBox(height: 16),
                      _DoctorPicker(
                        key: ValueKey('doc${k['id']}'),
                        kioskId: k['id'],
                        current: k['doctor_id'],
                        onSaved: () => setState(() => _v++),
                      ),
                      const SizedBox(height: 16),
                      _SettingsForm(
                        key: ValueKey(k['id']),
                        kioskId: k['id'],
                        initial: KioskSettings.fromJson(k['settings']),
                        onSaved: () => setState(() => _v++),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SettingsForm extends StatefulWidget {
  const _SettingsForm({super.key, required this.kioskId, required this.initial, required this.onSaved});
  final int kioskId;
  final KioskSettings initial;
  final VoidCallback onSaved;

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  final _form = GlobalKey<FormState>();
  late final k = widget.initial;
  late final _name = TextEditingController(text: k.kioskName);
  late final _spo2 = TextEditingController(text: '${k.spo2Seconds}');
  late final _ecg = TextEditingController(text: '${k.ecgSeconds}');
  late final _wf = TextEditingController(text: '${k.weightFactor}');
  late final _mount = TextEditingController(text: '${k.heightMountCm}');
  late final _toff = TextEditingController(text: '${k.tempOffset}');
  late final _tol = TextEditingController(text: '${k.stableTolerance}');
  late bool _skip = k.allowSkip;
  bool _busy = false;

  Widget _num(TextEditingController c, String label, String help, double lo, double hi, {bool integer = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
      decoration: InputDecoration(labelText: label, helperText: help),
      validator: (v) {
        final x = integer ? int.tryParse(v ?? '') : double.tryParse(v ?? '');
        return x == null || x < lo || x > hi ? 'Enter a ${integer ? 'whole ' : ''}number between $lo and $hi' : null;
      },
    ),
  );

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final s = KioskSettings()
      ..kioskName = _name.text.trim()
      ..allowSkip = _skip
      ..spo2Seconds = int.parse(_spo2.text)
      ..ecgSeconds = int.parse(_ecg.text)
      ..weightFactor = double.parse(_wf.text)
      ..heightMountCm = double.parse(_mount.text)
      ..tempOffset = double.parse(_toff.text)
      ..stableTolerance = double.parse(_tol.text);
    setState(() => _busy = true);
    try {
      await store.saveKioskSettings(widget.kioskId, s);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Settings saved. Kiosk picks them up within a minute.')));
      widget.onSaved();
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Kiosk display', style: t.titleMedium),
          const SizedBox(height: 12),
          TextFormField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Kiosk name'),
            validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow users to skip steps'),
            value: _skip,
            onChanged: (v) => setState(() => _skip = v),
          ),
          _num(_spo2, 'SpO₂ capture duration (s)', 'Finger-contact window', 5, 60, integer: true),
          _num(_ecg, 'ECG capture duration (s)', 'SRS suggests 30 s', 5, 60, integer: true),
          const SizedBox(height: 12),
          Text('Sensor calibration', style: t.titleMedium),
          const SizedBox(height: 12),
          _num(_wf, 'Load cell scale factor', 'Multiplier applied to HX711 weight', 0.5, 1.5),
          _num(_mount, 'Height sensor mount (cm)', 'VL53L1X distance from platform', 150, 250),
          _num(_toff, 'Temperature offset (°C)', 'Added to MLX90614 reading', -3, 3),
          _num(_tol, 'Weight stability tolerance (kg)', 'Re-prompt when reading fluctuates beyond this', 0.05, 2),
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save),
            label: Text(_busy ? 'Saving…' : 'Save settings'),
          ),
        ],
      ),
    );
  }
}

/// Which doctor receives this kiosk's patients (none = every doctor sees them).
class _DoctorPicker extends StatelessWidget {
  const _DoctorPicker({super.key, required this.kioskId, required this.current, required this.onSaved});
  final int kioskId;
  final int? current;
  final VoidCallback onSaved;

  @override
  Widget build(BuildContext context) => AsyncView(
    load: store.staffList,
    builder: (context, staff, _) => DropdownButtonFormField<int?>(
      initialValue: current,
      decoration: const InputDecoration(labelText: 'Doctor for this kiosk'),
      items: [
        const DropdownMenuItem<int?>(value: null, child: Text('Any doctor')),
        for (final d in staff.where((s) => s.role == Role.doctor && s.active)) DropdownMenuItem<int?>(value: d.id, child: Text(d.name)),
      ],
      onChanged: (id) async {
        try {
          await store.setKioskDoctor(kioskId, id);
          onSaved();
        } on ApiException catch (e) {
          if (context.mounted) showError(context, e);
        }
      },
    ),
  );
}

class _MedicinesPage extends StatefulWidget {
  const _MedicinesPage();

  @override
  State<_MedicinesPage> createState() => _MedicinesPageState();
}

class _MedicinesPageState extends State<_MedicinesPage> {
  int _v = 0;
  String _q = '';

  Future<void> _add() async {
    final c = {
      for (final k in ['name', 'strength', 'form', 'default_dose', 'default_days']) k: TextEditingController(),
    };
    c['form']!.text = 'tablet';
    c['default_dose']!.text = '1-0-1';
    c['default_days']!.text = '5';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add medicine'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (k, l) in [
                ('name', 'Name'),
                ('strength', 'Strength'),
                ('form', 'Form'),
                ('default_dose', 'Usual dose (M-N-N)'),
                ('default_days', 'Usual days'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: c[k],
                    decoration: InputDecoration(labelText: l),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || c['name']!.text.trim().isEmpty) return;
    try {
      await store.addMedicine({
        for (final e in c.entries) e.key: e.key == 'default_days' ? int.tryParse(e.value.text) ?? 5 : e.value.text.trim(),
      });
      setState(() => _v++);
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Add medicine')),
    body: AsyncView(
      key: ValueKey(_v),
      load: store.allMedicines,
      builder: (context, meds, _) {
        final shown = meds.where((m) => '${m['name']}'.toLowerCase().contains(_q.toLowerCase())).toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
          children: [
            TextField(
              decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'Search ${meds.length} medicines'),
              onChanged: (v) => setState(() => _q = v),
            ),
            const SizedBox(height: 8),
            for (final m in shown)
              ListTile(
                dense: true,
                title: Text('${m['name']} ${m['strength']}'),
                subtitle: Text('${m['form']} · usual ${m['default_dose']} × ${m['default_days']} days'),
                trailing: m['seeded'] == true ? null : const Chip(label: Text('added by staff')),
              ),
          ],
        );
      },
    ),
  );
}
