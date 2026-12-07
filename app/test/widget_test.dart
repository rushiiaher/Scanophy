import 'package:flutter_test/flutter_test.dart';
import 'package:scanophy/data.dart';
import 'package:scanophy/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('offline risk scoring matches backend rules', () {
    const normal = {Vital.weight: 65.0, Vital.height: 170.0, Vital.spo2: 98.0, Vital.pulse: 72.0, Vital.temp: 36.7, Vital.sys: 118.0, Vital.dia: 76.0};
    expect(scoreRisk(normal).risk, Risk.low);
    expect(scoreRisk({...normal, Vital.spo2: 90}).risk, Risk.moderate);
    expect(scoreRisk({...normal, Vital.spo2: 90, Vital.temp: 38.2, Vital.sys: 150}).risk, Risk.high);
    expect(scoreRisk({}).risk, Risk.low); // all skipped
  });

  test('session JSON parses', () {
    final s = Session.fromJson({
      'id': 5, 'captured_at': '2026-09-30T04:30:00+00:00', 'phone': null, 'risk': 'moderate',
      'recommendations': ['x'], 'readings': {'spo2': 91, 'temp': 36.5},
    });
    expect(s.readings[Vital.spo2], 91.0);
    expect(s.risk, Risk.moderate);
    expect(s.label, 'S5');
  });

  testWidgets('unconfigured device shows setup', (t) async {
    SharedPreferences.setMockInitialValues({});
    await store.init();
    await t.pumpWidget(const ScanophyApp());
    expect(find.text('Device setup'), findsOneWidget);
  });
}
