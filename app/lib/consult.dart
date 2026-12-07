import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'data.dart';
import 'doctor.dart';
import 'main.dart';
import 'pdf.dart';

/// One prescription line being edited. `medicine['id'] == null` = typed by the doctor, added to the catalogue on save.
class _Rx {
  _Rx(this.medicine, {String? dose, int? days, String instructions = ''})
    : dose = TextEditingController(text: dose ?? medicine['default_dose'] ?? '1-0-1'),
      days = TextEditingController(text: '${days ?? medicine['default_days'] ?? 5}'),
      instructions = TextEditingController(text: instructions);
  final Map<String, dynamic> medicine;
  final TextEditingController dose, days, instructions;

  Map<String, dynamic> toJson() => {
    if (medicine['id'] != null)
      'medicine_id': medicine['id']
    else
      'new_medicine': {
        for (final k in ['name', 'strength', 'form', 'default_dose', 'default_days']) k: medicine[k],
      },
    'dose': dose.text.trim(),
    'days': int.tryParse(days.text.trim()) ?? 1,
    'instructions': instructions.text.trim(),
  };
}

class ConsultScreen extends StatefulWidget {
  const ConsultScreen(this.sessionId, {super.key});
  final int sessionId;

  @override
  State<ConsultScreen> createState() => _ConsultScreenState();
}

class _ConsultScreenState extends State<ConsultScreen> {
  Map<String, dynamic>? _c;
  Object? _loadError;
  List<Map<String, dynamic>> _qa = [];
  Map<String, dynamic>? _pending; // current AI question {q, options}
  bool _questionsDone = false, _asking = false, _suggesting = false, _saving = false;
  String? _aiError, _choice;
  final _other = TextEditingController();
  Map<String, dynamic>? _suggestion;

  final _diagnosis = TextEditingController(), _notes = TextEditingController(), _test = TextEditingController();
  final _tests = <String>[];
  final _rx = <_Rx>[];
  DateTime? _followUp;
  int _searchKey = 0;

  int get _cid => _c!['id'];
  bool get _final => _c?['finalized_at'] != null;
  Session get _s => Session.fromJson(_c!['session']);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await store.startConsultation(widget.sessionId);
      _apply(c);
      if (!_final && _pending == null && _qa.isEmpty) _ask(null);
    } catch (e) {
      setState(() => _loadError = e);
    }
  }

  void _apply(Map<String, dynamic> c) {
    setState(() {
      _c = c;
      final qa = [for (final x in c['qa']) Map<String, dynamic>.from(x)];
      _pending = qa.isNotEmpty && qa.last['a'] == null ? qa.removeLast() : null;
      _qa = qa;
      _questionsDone = _qa.isNotEmpty && _pending == null;
      _suggestion = c['ai_suggestion'] == null ? null : Map<String, dynamic>.from(c['ai_suggestion']);
      _diagnosis.text = c['diagnosis'] ?? '';
      _notes.text = c['notes'] ?? '';
      _tests
        ..clear()
        ..addAll(List<String>.from(c['tests'] ?? const []));
      _followUp = c['follow_up'] == null ? null : DateTime.parse(c['follow_up']);
      _rx
        ..clear()
        ..addAll([
          for (final i in c['items'] ?? const [])
            _Rx(Map<String, dynamic>.from(i['medicine']), dose: i['dose'], days: i['days'], instructions: i['instructions'] ?? ''),
        ]);
    });
  }

  Future<void> _ask(String? answer) async {
    setState(() {
      _asking = true;
      _aiError = null;
    });
    try {
      final r = await store.nextQuestion(_cid, answer);
      setState(() {
        final qa = [for (final x in r['qa']) Map<String, dynamic>.from(x)];
        _pending = qa.isNotEmpty && qa.last['a'] == null ? qa.removeLast() : null;
        _qa = qa;
        _questionsDone = r['done'] == true;
        _choice = null;
        _other.clear();
      });
    } on ApiException catch (e) {
      setState(() => _aiError = e.message);
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  Future<void> _suggest() async {
    setState(() {
      _suggesting = true;
      _aiError = null;
    });
    try {
      final r = await store.aiSuggest(_cid);
      setState(() => _suggestion = r);
    } on ApiException catch (e) {
      setState(() => _aiError = e.message);
    } finally {
      if (mounted) setState(() => _suggesting = false);
    }
  }

  void _addRx(Map<String, dynamic> m, {String? dose, int? days, String instructions = ''}) {
    if (_rx.any((r) => r.medicine['id'] != null && r.medicine['id'] == m['id'])) return;
    setState(() => _rx.add(_Rx(m, dose: dose, days: days, instructions: instructions)));
  }

  Future<void> _newMedicine() async {
    final name = TextEditingController(), strength = TextEditingController(), form = TextEditingController(text: 'tablet');
    final dose = TextEditingController(text: '1-0-1'), days = TextEditingController(text: '5');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Medicine not in the list'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (c, l) in [
                (name, 'Name'),
                (strength, 'Strength (e.g. 500 mg)'),
                (form, 'Form'),
                (dose, 'Dose (M-N-N)'),
                (days, 'Days'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: c,
                    decoration: InputDecoration(labelText: l),
                  ),
                ),
              const Text('It will be saved to the medicine list for next time.'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    _addRx({
      'id': null,
      'name': name.text.trim(),
      'strength': strength.text.trim(),
      'form': form.text.trim().isEmpty ? 'tablet' : form.text.trim(),
      'default_dose': dose.text.trim().isEmpty ? '1-0-1' : dose.text.trim(),
      'default_days': int.tryParse(days.text) ?? 5,
    });
  }

  Future<void> _save({required bool finalize}) async {
    if (finalize) {
      if (_diagnosis.text.trim().isEmpty) return showError(context, 'Enter a diagnosis before finalising');
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Finalise consultation?'),
          content: const Text('The diagnosis and prescription are locked and sent to the patient\'s app.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Finalise')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _saving = true);
    try {
      final c = await store.saveConsultation(_cid, {
        'diagnosis': _diagnosis.text.trim(),
        'notes': _notes.text.trim(),
        'tests': _tests,
        'follow_up': _followUp == null
            ? null
            : '${_followUp!.year}-${_followUp!.month.toString().padLeft(2, '0')}-${_followUp!.day.toString().padLeft(2, '0')}',
        'items': [for (final r in _rx) r.toJson()],
        'finalize': finalize,
      });
      _apply(c);
      if (finalize) HapticFeedback.mediumImpact();
      if (mounted) showError(context, finalize ? 'Consultation finalised and sent to the patient' : 'Draft saved');
    } on ApiException catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_c == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Consultation')),
        body: Center(child: _loadError == null ? const CircularProgressIndicator() : Text('$_loadError')),
      );
    }
    final s = _s;
    final wide = MediaQuery.sizeOf(context).width >= 1100;
    final left = _PatientPanel(s);
    final right = [
      if (_aiError != null)
        Card(
          color: Theme.of(context).colorScheme.errorContainer,
          child: ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: Text(_aiError!),
            subtitle: const Text('You can continue without the AI: write the diagnosis and prescription below.'),
          ),
        ),
      if (!_final) ...[_questions(), const SizedBox(height: 16), _suggestionCard(), const SizedBox(height: 16)],
      _prescription(),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text('${s.tokenNo == null ? '' : 'Token #${s.tokenNo} · '}${s.patient?.name ?? ''}'),
        actions: [
          if (_final)
            FilledButton.tonalIcon(
              onPressed: () => printPrescription(s, _c!),
              icon: const Icon(Icons.print),
              label: const Text('Print / PDF'),
            ),
          const SizedBox(width: 12),
        ],
      ),
      body: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 440,
                  child: ListView(padding: const EdgeInsets.all(16), children: [left]),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: ListView(padding: const EdgeInsets.all(16), children: right),
                ),
              ],
            )
          : ListView(padding: const EdgeInsets.all(16), children: [left, const Divider(height: 32), ...right]),
      bottomNavigationBar: _final
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    const Spacer(),
                    OutlinedButton(onPressed: _saving ? null : () => _save(finalize: false), child: const Text('Save draft')),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: _saving ? null : () => _save(finalize: true),
                      icon: const Icon(Icons.verified_outlined),
                      label: const Text('Finalise & send'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _questions() {
    final t = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.smart_toy_outlined),
                const SizedBox(width: 8),
                Text('AI questions', style: t.titleMedium),
                const Spacer(),
                Text('${_qa.length} asked'),
              ],
            ),
            for (final (i, x) in _qa.indexed)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(radius: 12, child: Text('${i + 1}', style: const TextStyle(fontSize: 11))),
                title: Text('${x['q']}'),
                subtitle: Text('→ ${x['a']}', style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            if (_asking) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
            if (!_asking && _pending != null && !_questionsDone) ...[
              const Divider(),
              Text('${_pending!['q']}', style: t.titleLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final o in List<String>.from(_pending!['options'] ?? const []))
                    ChoiceChip(
                      label: Text(o),
                      selected: _choice == o,
                      onSelected: (_) => setState(() {
                        _choice = o;
                        _other.text = '';
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _other,
                onChanged: (_) => setState(() => _choice = null),
                decoration: const InputDecoration(labelText: 'Other answer', isDense: true),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton(onPressed: () => setState(() => _questionsDone = true), child: const Text('Finish questions')),
                  const Spacer(),
                  FilledButton(
                    onPressed: (_choice ?? _other.text.trim()).isEmpty ? null : () => _ask(_choice ?? _other.text.trim()),
                    child: const Text('Next question'),
                  ),
                ],
              ),
            ],
            if (!_asking && (_questionsDone || _pending == null))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_outline, color: Colors.green),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Questions finished')),
                    TextButton(
                      onPressed: () {
                        setState(() => _questionsDone = false);
                        if (_pending == null) _ask(null);
                      },
                      child: const Text('Ask more'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _suggestionCard() {
    final t = Theme.of(context).textTheme;
    final sg = _suggestion;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.lightbulb_outline),
                const SizedBox(width: 8),
                Text('AI suggestion', style: t.titleMedium),
                const Spacer(),
                FilledButton.tonalIcon(
                  onPressed: _suggesting ? null : _suggest,
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(
                    _suggesting
                        ? 'Thinking…'
                        : sg == null
                        ? 'Suggest diagnosis & medicines'
                        : 'Suggest again',
                  ),
                ),
              ],
            ),
            if (_suggesting) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
            if (sg != null) ...[
              const SizedBox(height: 8),
              for (final c in List<Map>.from(sg['conditions'] ?? const []))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Chip(label: Text('${c['likelihood']}')),
                  title: Text('${c['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${c['reason']}'),
                  trailing: TextButton(
                    onPressed: () => setState(
                      () => _diagnosis.text = _diagnosis.text.trim().isEmpty ? '${c['name']}' : '${_diagnosis.text.trim()}; ${c['name']}',
                    ),
                    child: const Text('Use'),
                  ),
                ),
              if ((sg['medicines'] as List?)?.isNotEmpty ?? false) ...[
                Row(
                  children: [
                    Text('Medicines', style: t.titleSmall),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        for (final m in sg['medicines']) {
                          _addRx(
                            Map<String, dynamic>.from(m['medicine']),
                            dose: m['dose'],
                            days: m['days'],
                            instructions: m['instructions'] ?? '',
                          );
                        }
                      },
                      child: const Text('Add all'),
                    ),
                  ],
                ),
                for (final m in sg['medicines'])
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${m['medicine']['name']} ${m['medicine']['strength']}'),
                    subtitle: Text('${m['dose']} · ${m['days']} days ${m['instructions'] ?? ''}'),
                    trailing: IconButton(
                      tooltip: 'Add to prescription',
                      icon: const Icon(Icons.add_circle_outline),
                      onPressed: () => _addRx(
                        Map<String, dynamic>.from(m['medicine']),
                        dose: m['dose'],
                        days: m['days'],
                        instructions: m['instructions'] ?? '',
                      ),
                    ),
                  ),
              ],
              if ((sg['tests'] as List?)?.isNotEmpty ?? false)
                Wrap(
                  spacing: 8,
                  children: [
                    Text('Tests: ', style: t.titleSmall),
                    for (final x in sg['tests'])
                      ActionChip(
                        label: Text('$x'),
                        avatar: const Icon(Icons.add, size: 16),
                        onPressed: () => setState(() => _tests.contains(x) ? null : _tests.add('$x')),
                      ),
                  ],
                ),
              if ((sg['red_flags'] as List?)?.isNotEmpty ?? false) ...[
                const SizedBox(height: 8),
                for (final x in sg['red_flags'])
                  Row(
                    children: [
                      const Icon(Icons.warning_amber, color: Colors.red, size: 18),
                      const SizedBox(width: 6),
                      Expanded(child: Text('$x')),
                    ],
                  ),
              ],
              const SizedBox(height: 8),
              Text('AI suggestion only. The doctor decides.', style: t.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _prescription() {
    final t = Theme.of(context).textTheme;
    final ro = _final;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.medical_services_outlined),
                const SizedBox(width: 8),
                Text(ro ? 'Final diagnosis & prescription' : 'Diagnosis & prescription', style: t.titleMedium),
                if (ro) ...[const Spacer(), const Chip(avatar: Icon(Icons.lock, size: 16), label: Text('Finalised'))],
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _diagnosis,
              readOnly: ro,
              decoration: const InputDecoration(labelText: 'Diagnosis'),
            ),
            const SizedBox(height: 16),
            Text('Medicines', style: t.titleSmall),
            for (final r in _rx)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 260,
                      child: Text(
                        '${r.medicine['name']} ${r.medicine['strength']} (${r.medicine['form']})${r.medicine['id'] == null ? '  · new' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: r.dose,
                        readOnly: ro,
                        decoration: const InputDecoration(labelText: 'Dose', isDense: true),
                      ),
                    ),
                    SizedBox(
                      width: 70,
                      child: TextField(
                        controller: r.days,
                        readOnly: ro,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Days', isDense: true),
                      ),
                    ),
                    SizedBox(
                      width: 200,
                      child: TextField(
                        controller: r.instructions,
                        readOnly: ro,
                        decoration: const InputDecoration(labelText: 'Instructions', isDense: true),
                      ),
                    ),
                    if (!ro)
                      IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline), onPressed: () => setState(() => _rx.remove(r))),
                  ],
                ),
              ),
            if (_rx.isEmpty) const Text('No medicines'),
            if (!ro) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Autocomplete<Map<String, dynamic>>(
                      key: ValueKey(_searchKey),
                      displayStringForOption: (m) => '${m['name']} ${m['strength']} (${m['form']})',
                      optionsBuilder: (v) async => v.text.trim().length < 2 ? const [] : await store.medicines(v.text.trim()),
                      onSelected: (m) {
                        _addRx(m);
                        setState(() => _searchKey++);
                      },
                      fieldViewBuilder: (context, c, focus, submit) => TextField(
                        controller: c,
                        focusNode: focus,
                        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), labelText: 'Search medicine list'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(onPressed: _newMedicine, icon: const Icon(Icons.add), label: const Text('Not in list')),
                ],
              ),
            ],
            const SizedBox(height: 16),
            Text('Tests', style: t.titleSmall),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [for (final x in _tests) InputChip(label: Text(x), onDeleted: ro ? null : () => setState(() => _tests.remove(x)))],
            ),
            if (!ro)
              TextField(
                controller: _test,
                decoration: const InputDecoration(labelText: 'Add test (press Enter)', isDense: true),
                onSubmitted: (v) {
                  if (v.trim().isNotEmpty) setState(() => _tests.add(v.trim()));
                  _test.clear();
                },
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  'Follow-up: ${_followUp == null ? 'none' : '${_followUp!.day}/${_followUp!.month}/${_followUp!.year}'}',
                  style: t.titleSmall,
                ),
                const Spacer(),
                if (!ro)
                  TextButton.icon(
                    icon: const Icon(Icons.event),
                    label: const Text('Pick date'),
                    onPressed: () async {
                      final d = await showDatePicker(
                        context: context,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                        initialDate: _followUp ?? DateTime.now().add(const Duration(days: 7)),
                      );
                      if (d != null) setState(() => _followUp = d);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _notes,
              readOnly: ro,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(labelText: 'Advice / notes for the patient'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Left column: who the patient is, what the kiosk measured and what they said.
class _PatientPanel extends StatelessWidget {
  const _PatientPanel(this.s);
  final Session s;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = s.patient;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(p?.name ?? '-', style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        Text('${p?.summary ?? ''} · +91 ${p?.phone ?? ''}'),
        const SizedBox(height: 8),
        Row(children: [RiskChip(s.risk), const Spacer(), Text(fmtDate(s.at))]),
        const SizedBox(height: 16),
        Text('Complaint', style: t.titleMedium),
        if (s.symptomsEn != null) Text(s.symptomsEn!, style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
        if (s.symptoms != null) Text('Patient said (${languages[s.language] ?? s.language ?? ''}): ${s.symptoms}', style: t.bodyMedium),
        if (s.symptoms == null) const Text('Not given'),
        const SizedBox(height: 16),
        VitalsGrid(s),
        const SizedBox(height: 16),
        Text('ECG', style: t.titleMedium),
        s.ecg.isEmpty ? const Text('Not captured') : EcgView(s.ecg.length > 2500 ? s.ecg.sublist(0, 2500) : s.ecg, height: 160),
        const SizedBox(height: 8),
        TextButton.icon(
          icon: const Icon(Icons.history),
          label: const Text('Full record & history'),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionDetail(s.id!))),
        ),
      ],
    );
  }
}
