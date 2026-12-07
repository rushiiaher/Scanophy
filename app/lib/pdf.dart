import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'data.dart';
import 'main.dart' show fmt, fmtDate;

/// Printable visit summary + prescription. `c` is a finalised consultation JSON.
// ponytail: built-in Helvetica has no Devanagari, so the PDF carries the English symptom summary only.
Future<void> printPrescription(Session s, Map<String, dynamic> c) => Printing.layoutPdf(
  name: 'Scanophy-${s.label}.pdf',
  onLayout: (format) async {
    final doc = pw.Document(title: 'Scanophy prescription ${s.label}');
    final p = s.patient;
    final r = s.readings;
    final vitals = [
      for (final v in [Vital.weight, Vital.height, Vital.spo2, Vital.pulse, Vital.temp])
        if (r[v] != null) '${v.label}: ${fmt(r[v]!)} ${v.unit}',
      if (r[Vital.sys] != null && r[Vital.dia] != null) 'BP: ${fmt(r[Vital.sys]!)}/${fmt(r[Vital.dia]!)} mmHg',
    ];
    final items = List<Map<String, dynamic>>.from(c['items'] ?? const []);
    final tests = List<String>.from(c['tests'] ?? const []);
    pw.Widget h(String text) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 14, bottom: 4),
      child: pw.Text(
        text,
        style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12, color: PdfColors.teal800),
      ),
    );
    doc.addPage(
      pw.MultiPage(
        pageFormat: format,
        margin: const pw.EdgeInsets.all(32),
        build: (_) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Scanophy Clinic',
                style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold, color: PdfColors.teal800),
              ),
              pw.Text('${s.label} · ${fmtDate(s.at)}'),
            ],
          ),
          pw.Text('Doctor: ${c['doctor'] ?? '-'}'),
          pw.Divider(),
          pw.Text('Patient: ${p?.name ?? '-'}   ${p?.summary ?? ''}   Phone: ${p?.phone ?? '-'}'),
          if (vitals.isNotEmpty) ...[h('Vitals'), pw.Text(vitals.join('    '))],
          if ((s.symptomsEn ?? '').isNotEmpty) ...[h('Complaint'), pw.Text(s.symptomsEn!)],
          h('Diagnosis'),
          pw.Text('${c['diagnosis'] ?? ''}', style: const pw.TextStyle(fontSize: 13)),
          if (items.isNotEmpty) ...[
            h('Rx'),
            pw.TableHelper.fromTextArray(
              headers: ['#', 'Medicine', 'Dose (M-N-N)', 'Days', 'Instructions'],
              data: [
                for (final (i, it) in items.indexed)
                  [
                    '${i + 1}',
                    '${it['medicine']['name']} ${it['medicine']['strength']} (${it['medicine']['form']})',
                    '${it['dose']}',
                    '${it['days']}',
                    '${it['instructions'] ?? ''}',
                  ],
              ],
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              cellAlignment: pw.Alignment.centerLeft,
            ),
          ],
          if (tests.isNotEmpty) ...[h('Investigations'), pw.Text(tests.join(', '))],
          if (c['follow_up'] != null) ...[h('Follow-up'), pw.Text('${c['follow_up']}')],
          if ((c['notes'] ?? '').toString().isNotEmpty) ...[h('Advice'), pw.Text('${c['notes']}')],
          pw.SizedBox(height: 40),
          pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Signature: ____________________')),
        ],
      ),
    );
    return doc.save();
  },
);
