import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Names match the backend's vital keys.
enum Vital {
  weight('Weight', 'kg'),
  height('Height', 'cm'),
  spo2('SpO₂', '%'),
  pulse('Pulse', 'bpm'),
  temp('Temperature', '°C'),
  sys('Systolic', 'mmHg'),
  dia('Diastolic', 'mmHg');

  const Vital(this.label, this.unit);
  final String label, unit;
}

enum Risk { low, moderate, high }

enum Role {
  doctor('doctor', 'Doctor'),
  superAdmin('super_admin', 'Super Admin');

  const Role(this.api, this.label);
  final String api, label;
  static Role fromApi(String s) => values.firstWhere((r) => r.api == s);
}

class Staff {
  Staff.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      name = j['name'],
      username = j['username'],
      role = Role.fromApi(j['role']),
      active = j['active'];
  final int id;
  final String name, username;
  final Role role;
  final bool active;
}

class Patient {
  Patient.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      name = j['name'],
      phone = j['phone'],
      gender = j['gender'],
      age = j['age'],
      hasApp = j['has_app'] ?? false;
  final int? id; // null on masked admin views
  final String? name, gender;
  final String? phone;
  final int? age;
  final bool hasApp;

  String get summary => [if (age != null) '$age y', if (gender != null) gender![0].toUpperCase() + gender!.substring(1)].join(' · ');
}

const languages = {'mr': 'मराठी', 'hi': 'हिंदी', 'en': 'English'};

class Session {
  Session({this.id, required this.at, required this.readings, this.patient, this.ecg = const [], this.symptoms}) {
    final r = scoreRisk(readings);
    risk = r.risk;
    recommendations = r.recommendations;
  }

  Session.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      at = DateTime.parse(j['captured_at']),
      patient = j['patient'] == null ? null : Patient.fromJson(j['patient']),
      readings = {for (final e in (j['readings'] as Map).entries) Vital.values.byName(e.key): (e.value as num).toDouble()},
      ecg = [for (final x in j['ecg'] ?? const []) (x as num).toDouble()],
      risk = Risk.values.byName(j['risk']),
      recommendations = List<String>.from(j['recommendations']),
      symptoms = j['symptoms'],
      language = j['language'],
      symptomsEn = j['symptoms_en'],
      status = j['status'],
      tokenNo = j['token_no'],
      consultation = j['consultation'] == null ? null : Map<String, dynamic>.from(j['consultation']),
      history = [for (final h in j['history'] ?? const []) Session.fromJson(h)];

  /// null = not yet synced to the server (scored locally).
  final int? id;
  final DateTime at;
  final Patient? patient;
  final Map<Vital, double> readings;
  final List<double> ecg;
  late final Risk risk;
  late final List<String> recommendations;
  String? symptoms, language, symptomsEn, status;
  int? tokenNo;
  Map<String, dynamic>? consultation; // finalised consultation (patient app)
  List<Session> history = const [];

  String get label => id == null ? 'Pending sync' : 'S$id';

  double? get bmi {
    final w = readings[Vital.weight], h = readings[Vital.height];
    if (w == null || h == null || h == 0) return null;
    return w / pow(h / 100, 2);
  }
}

/// Measurement stages of the guided kiosk flow, in order (SRS 3.2–3.6).
enum Stage {
  weight('Weight', 'Please step onto the platform and stand still.', [Vital.weight]),
  height('Height', 'Stand straight under the sensor, heels against the back plate.', [Vital.height]),
  spo2('SpO₂ & Pulse', 'Place your index finger on the sensor and keep it still.', [Vital.spo2, Vital.pulse]),
  temp('Temperature', 'Bring your forehead close to the temperature sensor.', [Vital.temp]),
  bp('Blood Pressure', 'Wrap the cuff on your left upper arm, 2 cm above the elbow. Sit still.', [Vital.sys, Vital.dia]),
  ecg('ECG', 'Hold both metal pads firmly with each hand and relax.', []);

  const Stage(this.title, this.instruction, this.vitals);
  final String title, instruction;
  final List<Vital> vitals;
}

/// Mirrors backend KioskSettings (snake_case JSON).
class KioskSettings {
  KioskSettings();
  KioskSettings.fromJson(Map<String, dynamic> j)
    : kioskName = j['kiosk_name'],
      allowSkip = j['allow_skip'],
      spo2Seconds = j['spo2_seconds'],
      ecgSeconds = j['ecg_seconds'],
      weightFactor = (j['weight_factor'] as num).toDouble(),
      heightMountCm = (j['height_mount_cm'] as num).toDouble(),
      tempOffset = (j['temp_offset'] as num).toDouble(),
      stableTolerance = (j['stable_tolerance'] as num).toDouble();

  String kioskName = 'Scanophy Kiosk';
  bool allowSkip = true;
  int spo2Seconds = 15;
  int ecgSeconds = 30;
  double weightFactor = 1.0;
  double heightMountCm = 210;
  double tempOffset = 0.0;
  double stableTolerance = 0.2;

  Map<String, dynamic> toJson() => {
    'kiosk_name': kioskName,
    'allow_skip': allowSkip,
    'spo2_seconds': spo2Seconds,
    'ecg_seconds': ecgSeconds,
    'weight_factor': weightFactor,
    'height_mount_cm': heightMountCm,
    'temp_offset': tempOffset,
    'stable_tolerance': stableTolerance,
  };
}

/// Offline fallback only; the server's scoring is authoritative. Mirrors backend app/scoring.py.
({Risk risk, List<String> recommendations}) scoreRisk(Map<Vital, double> v) {
  final recs = <String>[];
  final w = v[Vital.weight], h = v[Vital.height];
  if (w != null && h != null && h > 0) {
    final bmi = w / pow(h / 100, 2);
    if (bmi >= 30) {
      recs.add('BMI is in the obese range. Consider a diet and exercise plan.');
    } else if (bmi >= 25) {
      recs.add('BMI is above the healthy range. Regular activity is recommended.');
    } else if (bmi < 18.5) {
      recs.add('BMI is below the healthy range. Consider a nutrition review.');
    }
  }
  final spo2 = v[Vital.spo2];
  if (spo2 != null && spo2 < 94) recs.add('Oxygen saturation is low. Please consult a doctor.');
  final pulse = v[Vital.pulse];
  if (pulse != null && (pulse > 100 || pulse < 50)) recs.add('Pulse rate is outside the normal resting range.');
  final t = v[Vital.temp];
  if (t != null && t >= 37.5) recs.add('Temperature is elevated. Rest, hydrate and monitor for fever.');
  final sys = v[Vital.sys] ?? 0, dia = v[Vital.dia] ?? 0;
  if (sys >= 140 || dia >= 90) {
    recs.add('Blood pressure is high. Reduce salt intake and consult a doctor.');
  } else if (sys >= 130 || dia >= 80) {
    recs.add('Blood pressure is slightly elevated. Monitor regularly.');
  }
  final risk = recs.length >= 3 ? Risk.high : (recs.isEmpty ? Risk.low : Risk.moderate);
  if (recs.isEmpty) recs.add('All screened values are within normal ranges. Keep up a healthy lifestyle.');
  return (risk: risk, recommendations: recs);
}

/// Simulated sensor source. Replace with the ESP32 serial link (USB-OTG) later.
class SensorSim {
  final _rng = Random();
  double _around(double base, double spread) => base + (_rng.nextDouble() * 2 - 1) * spread;
  double _r1(double x) => (x * 10).roundToDouble() / 10;

  Map<Vital, double> read(Stage s, KioskSettings k) => switch (s) {
    Stage.weight => {Vital.weight: _r1(_around(68, 14) * k.weightFactor)},
    Stage.height => {Vital.height: _r1(k.heightMountCm - _around(45, 12))},
    Stage.spo2 => {Vital.spo2: _around(97, 3).roundToDouble().clamp(85, 100), Vital.pulse: _around(78, 18).roundToDouble()},
    Stage.temp => {Vital.temp: _r1(_around(36.8, 0.8) + k.tempOffset)},
    Stage.bp => {Vital.sys: _around(124, 20).roundToDouble(), Vital.dia: _around(80, 12).roundToDouble()},
    Stage.ecg => {},
  };

  /// Synthetic single-lead ECG: repeating P-QRS-T complex plus noise, 250 Hz.
  List<double> ecg(int seconds, {double bpm = 75}) {
    const hz = 250;
    final period = 60 / bpm;
    return List.generate(seconds * hz, (i) {
      final t = (i / hz) % period / period;
      double g(double c, double w, double a) => a * exp(-pow((t - c) / w, 2));
      final v =
          g(0.2, 0.025, 0.12) -
          g(0.37, 0.008, 0.15) +
          g(0.4, 0.01, 1.0) -
          g(0.43, 0.008, 0.25) +
          g(0.65, 0.04, 0.3) +
          (_rng.nextDouble() - 0.5) * 0.04;
      return (v * 1000).roundToDouble() / 1000;
    });
  }
}

class ApiException implements Exception {
  ApiException(this.message, [this.status]);
  final String message;
  final int? status; // null = server unreachable
  @override
  String toString() => message;
}

String _randomId() => List.generate(16, (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join();

String _todayStartUtc() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day).toUtc().toIso8601String();
}

class Store extends ChangeNotifier {
  late SharedPreferences _prefs;
  String? baseUrl, kioskKey;
  int? kioskId;
  KioskSettings settings = KioskSettings();
  Staff? current;
  String? _token;
  List<Map<String, dynamic>> pending = []; // sessions not yet accepted by the server (FR-10.1)
  Timer? _timer;

  bool get isKiosk => kioskKey != null;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    baseUrl = _prefs.getString('baseUrl');
    kioskKey = _prefs.getString('kioskKey');
    pending = [for (final p in jsonDecode(_prefs.getString('pending') ?? '[]')) Map<String, dynamic>.from(p)];
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    if (!isKiosk) return;
    _tick();
    // Heartbeat (drives "kiosk online" on the owner dashboard), settings refresh, and offline retry (FR-10.2).
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _tick());
  }

  Future<void> _tick() async {
    try {
      await refreshKiosk();
      await sync();
    } on ApiException {
      // offline; next tick retries
    }
  }

  /// Validates the server (and kiosk key, if given) before saving.
  Future<void> configure(String url, String? key) async {
    final (oldUrl, oldKey) = (baseUrl, kioskKey);
    baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    kioskKey = key == null || key.trim().isEmpty ? null : key.trim();
    try {
      await _req('GET', '/health');
      if (isKiosk) await refreshKiosk();
    } catch (_) {
      baseUrl = oldUrl;
      kioskKey = oldKey;
      rethrow;
    }
    await _prefs.setString('baseUrl', baseUrl!);
    isKiosk ? await _prefs.setString('kioskKey', kioskKey!) : await _prefs.remove('kioskKey');
    _startTimer();
    notifyListeners();
  }

  Future<dynamic> _req(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    bool kiosk = false,
    bool asPatient = false,
    int timeout = 15,
  }) async {
    final http.Response res;
    final token = asPatient ? _patientToken : _token;
    try {
      final req = http.Request(method, Uri.parse('$baseUrl$path').replace(queryParameters: query))
        ..headers.addAll({
          'Content-Type': 'application/json',
          if (kiosk) 'X-Kiosk-Key': kioskKey!,
          if (!kiosk && token != null) 'Authorization': 'Bearer $token',
        });
      if (body != null) req.body = jsonEncode(body);
      res = await http.Response.fromStream(await req.send()).timeout(Duration(seconds: timeout));
    } catch (_) {
      throw ApiException('Cannot reach the Scanophy server');
    }
    final data = res.body.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode < 400) return data;
    final detail = data is Map ? data['detail'] : null;
    if (res.statusCode == 401 && !kiosk && token != null) {
      throw ApiException('Session expired, please log in again', 401);
    }
    final msg = detail is String
        ? detail
        : detail is List && detail.isNotEmpty
        ? '${detail.first['msg']}'
        : null;
    throw ApiException(msg ?? 'Request failed (${res.statusCode})', res.statusCode);
  }

  // ---- staff auth ----

  Future<Staff> login(String username, String password) async {
    final j = await _req('POST', '/auth/login', body: {'username': username.trim(), 'password': password});
    _token = j['token'];
    current = Staff.fromJson(j['staff']);
    notifyListeners();
    return current!;
  }

  void logout() {
    _token = null;
    current = null;
    notifyListeners();
  }

  // ---- kiosk ----

  Future<void> refreshKiosk() async {
    final j = await _req('GET', '/kiosk/me', kiosk: true);
    kioskId = j['id'];
    settings = KioskSettings.fromJson(j['settings']);
    notifyListeners();
  }

  /// Uploads a finished session. If the server is unreachable (or erroring), the session is queued on disk
  /// and a locally scored copy is returned (FR-10.1, FR-10.3).
  Future<Session> submit({
    required Map<Vital, double> readings,
    required Map<Vital, DateTime> times,
    required List<double> ecg,
    Patient? patient,
    String? symptoms,
    String? language,
  }) async {
    final at = DateTime.now().toUtc();
    final payload = {
      'client_id': _randomId(),
      'captured_at': at.toIso8601String(),
      'patient_id': patient?.id,
      'symptoms': symptoms,
      'language': language,
      'readings': [
        for (final e in readings.entries)
          {'vital': e.key.name, 'value': e.value, 'captured_at': (times[e.key] ?? at).toUtc().toIso8601String()},
      ],
      if (ecg.isNotEmpty) 'ecg': {'sample_rate': 250, 'samples': ecg},
    };
    try {
      return Session.fromJson(await _req('POST', '/kiosk/sessions', body: payload, kiosk: true));
    } on ApiException catch (e) {
      if (e.status != null && e.status! < 500) rethrow; // rejected input, retrying won't help
      pending.add(payload);
      await _savePending();
      notifyListeners();
      return Session(at: at, readings: readings, ecg: ecg, patient: patient, symptoms: symptoms);
    }
  }

  /// QR the patient scans with the app: `(code, qr payload)`.
  Future<(String, String)> newPairing() async {
    final j = await _req('POST', '/kiosk/pairings', kiosk: true);
    return (j['code'] as String, j['qr'] as String);
  }

  /// Patient who scanned the code, or null; `expired` when the QR must be replaced.
  Future<({Patient? patient, bool expired})> pairingStatus(String code) async {
    final j = await _req('GET', '/kiosk/pairings/$code', kiosk: true);
    return (patient: j['patient'] == null ? null : Patient.fromJson(j['patient']), expired: j['expired'] as bool);
  }

  Future<({Patient patient, bool existing})> walkIn(String phone, String name, DateTime dob, String gender) async {
    final j = await _req('POST', '/kiosk/patients', kiosk: true, body: _patientBody(phone, name, dob, gender));
    return (patient: Patient.fromJson(j['patient']), existing: j['existing'] as bool);
  }

  Map<String, dynamic> _patientBody(String phone, String name, DateTime dob, String gender) => {
    'phone': phone.trim(),
    'name': name.trim(),
    'dob': '${dob.year.toString().padLeft(4, '0')}-${dob.month.toString().padLeft(2, '0')}-${dob.day.toString().padLeft(2, '0')}',
    'gender': gender,
  };

  bool _syncing = false;
  Future<void> sync() async {
    if (_syncing || pending.isEmpty) return;
    _syncing = true;
    try {
      while (pending.isNotEmpty) {
        try {
          await _req('POST', '/kiosk/sessions', body: pending.first, kiosk: true);
        } on ApiException catch (e) {
          if (e.status == null || e.status! >= 500) rethrow;
          debugPrint('Dropping rejected queued session: $e'); // 4xx: malformed, would block the queue forever
        }
        pending.removeAt(0);
        await _savePending();
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  Future<void> _savePending() => _prefs.setString('pending', jsonEncode(pending));

  // ---- doctor ----

  Future<Map<String, dynamic>> doctorStats() async =>
      Map<String, dynamic>.from(await _req('GET', '/doctor/stats', query: {'today_start': _todayStartUtc()}));

  Future<({int total, List<Session> items})> doctorSessions({String q = '', Risk? risk}) async {
    final j = await _req('GET', '/doctor/sessions', query: {if (q.isNotEmpty) 'q': q, if (risk != null) 'risk': risk.name, 'limit': '100'});
    return (total: j['total'] as int, items: [for (final s in j['items']) Session.fromJson(s)]);
  }

  Future<Session> doctorSession(int id) async => Session.fromJson(await _req('GET', '/doctor/sessions/$id'));

  Future<List<Session>> doctorQueue() async => [for (final s in await _req('GET', '/doctor/queue')) Session.fromJson(s)];

  /// Consultation JSON (see backend consult._full): qa, ai_suggestion, diagnosis, items, session, ...
  Future<Map<String, dynamic>> startConsultation(int sessionId) async =>
      Map<String, dynamic>.from(await _req('POST', '/doctor/sessions/$sessionId/consultation', timeout: 45));

  /// `{done, question, options, qa}`; throws ApiException(503) when the AI is unavailable.
  Future<Map<String, dynamic>> nextQuestion(int cid, String? answer) async =>
      Map<String, dynamic>.from(await _req('POST', '/doctor/consultations/$cid/next', body: {'answer': answer}, timeout: 45));

  Future<Map<String, dynamic>> aiSuggest(int cid) async =>
      Map<String, dynamic>.from(await _req('POST', '/doctor/consultations/$cid/suggest', timeout: 60));

  Future<Map<String, dynamic>> saveConsultation(int cid, Map<String, dynamic> body) async =>
      Map<String, dynamic>.from(await _req('PUT', '/doctor/consultations/$cid', body: body));

  Future<List<Map<String, dynamic>>> medicines(String q) async => [
    for (final m in await _req('GET', '/medicines', query: {'q': q})) Map<String, dynamic>.from(m),
  ];

  // ---- patient app ----

  String? _patientToken;
  Patient? patient;

  bool get patientLoggedIn => _patientToken != null;

  Future<void> _patientAuth(Map<String, dynamic> j) async {
    _patientToken = j['token'];
    patient = Patient.fromJson(j['patient']);
    await _prefs.setString('patientToken', _patientToken!);
    notifyListeners();
  }

  /// Restores a saved patient login; drops it if expired.
  Future<void> restorePatient() async {
    _patientToken = _prefs.getString('patientToken');
    if (_patientToken == null) return;
    try {
      patient = Patient.fromJson(await _req('GET', '/patient/me', asPatient: true));
    } on ApiException catch (e) {
      if (e.status == 401) await patientLogout();
    }
    notifyListeners();
  }

  Future<void> patientRegister(String phone, String name, DateTime dob, String gender, String password) async =>
      _patientAuth(await _req('POST', '/patient/register', body: {..._patientBody(phone, name, dob, gender), 'password': password}));

  Future<void> patientLogin(String phone, String password) async =>
      _patientAuth(await _req('POST', '/patient/login', body: {'phone': phone.trim(), 'password': password}));

  Future<void> patientLogout() async {
    _patientToken = null;
    patient = null;
    await _prefs.remove('patientToken');
    notifyListeners();
  }

  Future<void> pairKiosk(String code) => _req('POST', '/patient/pair', body: {'code': code}, asPatient: true);

  Future<List<Session>> visits() async => [for (final s in await _req('GET', '/patient/visits', asPatient: true)) Session.fromJson(s)];

  Future<Session> visit(int id) async => Session.fromJson(await _req('GET', '/patient/visits/$id', asPatient: true));

  // ---- super admin ----

  Future<Map<String, dynamic>> overview() async =>
      Map<String, dynamic>.from(await _req('GET', '/admin/overview', query: {'today_start': _todayStartUtc()}));

  Future<List<Staff>> staffList() async => [for (final s in await _req('GET', '/admin/staff')) Staff.fromJson(s)];

  Future<void> addStaff(String name, String username, String password, Role role) =>
      _req('POST', '/admin/staff', body: {'name': name, 'username': username, 'password': password, 'role': role.api});

  Future<void> updateStaff(int id, Map<String, dynamic> patch) => _req('PATCH', '/admin/staff/$id', body: patch);

  Future<void> deleteStaff(int id) => _req('DELETE', '/admin/staff/$id');

  Future<List<Map<String, dynamic>>> kiosks() async => [for (final k in await _req('GET', '/admin/kiosks')) Map<String, dynamic>.from(k)];

  /// Returns the new kiosk's API key (only time it is visible).
  Future<String> addKiosk(String name) async => (await _req('POST', '/admin/kiosks', body: {'name': name}))['api_key'];

  Future<void> setKioskDoctor(int kioskId, int? doctorId) => _req('PUT', '/admin/kiosks/$kioskId/doctor', body: {'doctor_id': doctorId});

  Future<List<Map<String, dynamic>>> allMedicines() async => [
    for (final m in await _req('GET', '/admin/medicines')) Map<String, dynamic>.from(m),
  ];

  Future<void> addMedicine(Map<String, dynamic> m) => _req('POST', '/admin/medicines', body: m);

  Future<void> saveKioskSettings(int id, KioskSettings s) async {
    await _req('PUT', '/admin/kiosks/$id/settings', body: s.toJson());
    if (id == kioskId) settings = s; // this device is that kiosk
    notifyListeners();
  }
}

final store = Store();
