import 'dart:async';

import 'package:flutter/material.dart';

import 'consult.dart';
import 'data.dart';
import 'main.dart';

class DoctorDashboard extends StatefulWidget {
  const DoctorDashboard({super.key});

  @override
  State<DoctorDashboard> createState() => _DoctorDashboardState();
}

class _DoctorDashboardState extends State<DoctorDashboard> {
  final _search = TextEditingController();
  String _q = '';
  Risk? _risk;
  int _refresh = 0;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text('Doctor · ${store.current?.name ?? ''}'),
          actions: [
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => setState(() => _refresh++)),
            IconButton(tooltip: 'Logout', icon: const Icon(Icons.logout), onPressed: () => logout(context)),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.people_alt_outlined), text: 'Waiting patients'),
              Tab(icon: Icon(Icons.folder_shared_outlined), text: 'All records'),
            ],
          ),
        ),
        body: TabBarView(children: [const _Queue(), _records(context)]),
      ),
    );
  }

  Widget _records(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        AsyncView(
          key: ValueKey('stats$_refresh'),
          load: store.doctorStats,
          builder: (_, st, _) => Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              StatCard('Identified sessions', '${st['sessions']}', Icons.folder_shared_outlined),
              StatCard('Unique patients', '${st['patients']}', Icons.people_outline),
              StatCard('High risk', '${st['high_risk']}', Icons.warning_amber, color: Colors.red),
              StatCard('Today', '${st['today']}', Icons.today_outlined),
            ],
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: 'Search by name, mobile number or session ID',
            suffixIcon: _q.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.clear),
                    onPressed: () => setState(() {
                      _search.clear();
                      _q = '';
                    }),
                  ),
          ),
          onSubmitted: (v) => setState(() => _q = v.trim().replaceFirst(RegExp(r'^S', caseSensitive: false), '')),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(label: const Text('All'), selected: _risk == null, onSelected: (_) => setState(() => _risk = null)),
            for (final r in Risk.values)
              ChoiceChip(
                label: Text(r.name[0].toUpperCase() + r.name.substring(1)),
                selected: _risk == r,
                onSelected: (_) => setState(() => _risk = r),
              ),
          ],
        ),
        const SizedBox(height: 12),
        AsyncView(
          key: ValueKey('$_q|$_risk|$_refresh'),
          load: () => store.doctorSessions(q: _q, risk: _risk),
          builder: (context, res, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (res.items.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: Text('No sessions found')),
                ),
              if (res.total > res.items.length)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('Showing latest ${res.items.length} of ${res.total}. Refine the search to narrow down.'),
                ),
              for (final s in res.items)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: riskColor(s.risk).withValues(alpha: 0.2),
                      child: Icon(Icons.person, color: riskColor(s.risk)),
                    ),
                    title: Text('${s.patient?.name ?? ''} · +91 ${s.patient?.phone ?? ''}'),
                    subtitle: Text('${s.label} · ${fmtDate(s.at)}'),
                    trailing: RiskChip(s.risk),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionDetail(s.id!))),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Live queue for this doctor, refreshed every 3 s.
class _Queue extends StatefulWidget {
  const _Queue();

  @override
  State<_Queue> createState() => _QueueState();
}

class _QueueState extends State<_Queue> {
  List<Session>? _items;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await store.doctorQueue();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme, cs = Theme.of(context).colorScheme;
    final items = _items;
    if (items == null) return Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!));
    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.event_seat_outlined, size: 64, color: cs.outline),
            const SizedBox(height: 8),
            Text('No patients waiting', style: t.titleMedium),
            if (_error != null) Text(_error!, style: TextStyle(color: cs.error)),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_error != null) Text(_error!, style: TextStyle(color: cs.error)),
        for (final s in items)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ConsultScreen(s.id!)));
                _load();
              },
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor: riskColor(s.risk).withValues(alpha: 0.15),
                      child: Text(
                        '#${s.tokenNo ?? '-'}',
                        style: t.titleMedium?.copyWith(color: riskColor(s.risk), fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(s.patient?.name ?? '-', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                              ),
                              const SizedBox(width: 8),
                              Text(s.patient?.summary ?? ''),
                              const Spacer(),
                              if (s.status == 'in_consultation') const Chip(label: Text('In consultation')),
                              const SizedBox(width: 8),
                              RiskChip(s.risk),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(s.symptomsEn ?? s.symptoms ?? 'No complaint given', style: t.bodyLarge),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final v in [Vital.spo2, Vital.pulse, Vital.temp, Vital.weight])
                                if (s.readings[v] != null)
                                  Chip(visualDensity: VisualDensity.compact, label: Text('${v.label} ${fmt(s.readings[v]!)} ${v.unit}')),
                              if (s.readings[Vital.sys] != null && s.readings[Vital.dia] != null)
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text('BP ${fmt(s.readings[Vital.sys]!)}/${fmt(s.readings[Vital.dia]!)}'),
                                ),
                              Chip(visualDensity: VisualDensity.compact, label: Text('Arrived ${fmtDate(s.at).split(' ').last}')),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class SessionDetail extends StatelessWidget {
  const SessionDetail(this.id, {super.key});
  final int id;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text('Session S$id')),
      body: AsyncView(
        load: () => store.doctorSession(id),
        builder: (context, s, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                RiskChip(s.risk, large: true),
                const SizedBox(width: 12),
                Text('${s.patient?.name ?? ''} · ${s.patient?.summary ?? ''} · +91 ${s.patient?.phone ?? ''}', style: t.titleMedium),
                const Spacer(),
                Text(fmtDate(s.at)),
              ],
            ),
            const SizedBox(height: 16),
            VitalsGrid(s),
            const SizedBox(height: 16),
            Text('ECG', style: t.titleMedium),
            s.ecg.isEmpty ? const Text('Not captured (skipped)') : EcgView(s.ecg, height: 180),
            const SizedBox(height: 16),
            Text('AI recommendations', style: t.titleMedium),
            for (final r in s.recommendations) ListTile(dense: true, leading: const Icon(Icons.tips_and_updates_outlined), title: Text(r)),
            const Text(disclaimer, style: TextStyle(fontStyle: FontStyle.italic)),
            const Divider(height: 32),
            Text('Session history (${s.history.length})', style: t.titleMedium),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                showCheckboxColumn: false,
                columns: const [
                  DataColumn(label: Text('Date')),
                  DataColumn(label: Text('Weight'), numeric: true),
                  DataColumn(label: Text('SpO₂'), numeric: true),
                  DataColumn(label: Text('Pulse'), numeric: true),
                  DataColumn(label: Text('Temp'), numeric: true),
                  DataColumn(label: Text('BP')),
                  DataColumn(label: Text('Risk')),
                ],
                rows: [
                  for (final h in s.history)
                    DataRow(
                      selected: h.id == s.id,
                      onSelectChanged: h.id == s.id
                          ? null
                          : (_) => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => SessionDetail(h.id!))),
                      cells: [
                        DataCell(Text(fmtDate(h.at))),
                        for (final v in [Vital.weight, Vital.spo2, Vital.pulse, Vital.temp])
                          DataCell(Text(h.readings[v] == null ? '—' : fmt(h.readings[v]!))),
                        DataCell(
                          Text(
                            h.readings[Vital.sys] == null || h.readings[Vital.dia] == null
                                ? '—'
                                : '${fmt(h.readings[Vital.sys]!)}/${fmt(h.readings[Vital.dia]!)}',
                          ),
                        ),
                        DataCell(RiskChip(h.risk)),
                      ],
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
