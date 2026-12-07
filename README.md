# Scanophy

Scanophy is a health screening kiosk for primary-care clinics. A patient walks up to the kiosk, gets their vitals
measured by sensors (SpO₂, pulse, temperature, ECG, and later weight, height and BP), describes how they feel by voice
in Marathi, Hindi or English, and gets a queue token. The doctor sees the patient in a live queue with vitals and an
English summary of the symptoms, runs an AI-assisted consultation, writes the prescription and prints it. The patient
can see every visit later in the patient app.

The AI only suggests. The doctor makes every decision and is the only one who can finalise a consultation.

---

## 1. The big picture

```
                 USB serial (JSON lines)
 ┌──────────────┐  115200 baud        ┌────────────────────────┐        HTTP/JSON        ┌──────────────────────┐
 │  ESP32 board │ ◄─────────────────► │  Kiosk app (Flutter)   │ ──────────────────────► │  Backend (FastAPI)   │
 │  firmware/   │                     │  app/  (web, Chrome)   │   X-Kiosk-Key header    │  backend/            │
 │  sensors     │                     └────────────────────────┘                         │                      │
 └──────────────┘                                                                        │  PostgreSQL (Neon)   │
                                      ┌────────────────────────┐   Bearer JWT (doctor,   │  or SQLite (tests)   │
                                      │  Doctor / Admin app    │ ──────────────────────► │                      │
                                      │  app/  (same codebase) │   super admin)          │  Google Gemini (AI)  │
                                      └────────────────────────┘                         │  for summaries,      │
                                      ┌────────────────────────┐   Bearer JWT (patient)  │  questions and       │
                                      │  Patient app (Android) │ ──────────────────────► │  suggestions         │
                                      │  app/  APP=patient     │                         └──────────────────────┘
                                      └────────────────────────┘
```

There are three moving parts:

| Part | Folder | Tech | What it does |
|---|---|---|---|
| Firmware | `firmware/` | ESP32, Arduino, PlatformIO | Reads the sensors and sends values to the kiosk over USB |
| App | `app/` | Flutter (one codebase, 4 roles) | Kiosk screens, doctor dashboard, admin dashboard, patient app |
| Backend | `backend/` | Python, FastAPI, SQLAlchemy, Alembic | Stores everything, scores risk, runs the queue, calls the AI |

The same Flutter code builds every app. Which screens you see depends on how the device is set up:

- **Kiosk device**: set up with a kiosk API key → public kiosk flow (no login).
- **Staff device**: no kiosk key → login screen → doctor dashboard or admin dashboard, depending on the account role.
- **Patient app**: built with `--dart-define=APP=patient` → patient login/register and visit history.

---

## 2. Project structure

```
main/
├── README.md                ← you are here
├── app/                     Flutter app (kiosk + doctor + admin + patient)
│   ├── pubspec.yaml         Dart dependencies
│   ├── lib/
│   │   ├── main.dart        Entry point. Decides which app to show (setup / kiosk / login / patient).
│   │   │                    Also shared widgets: VitalsGrid, EcgView, RiskChip, StatCard, AsyncView.
│   │   ├── data.dart        The data layer. Models (Session, Patient, Staff, KioskSettings), the `Store`
│   │   │                    singleton that talks to the backend, the offline upload queue, and an offline
│   │   │                    copy of the risk scoring rules.
│   │   ├── kiosk.dart       Kiosk patient flow: Welcome (pairing QR) → walk-in form → Consent →
│   │   │                    Measure (each sensor) → Symptoms (voice) → Processing → Report / token.
│   │   ├── doctor.dart      Doctor dashboard: live queue (polls every 2 s), stats, past sessions.
│   │   ├── consult.dart     Consultation screen: AI questions one at a time, AI suggestion,
│   │   │                    diagnosis / tests / follow-up / prescription editor, finalise.
│   │   ├── admin.dart       Super admin dashboard: overview, staff accounts, kiosks (settings,
│   │   │                    calibration, assigned doctor, new API key), medicine catalogue.
│   │   ├── patient.dart     Patient app: register/login, scan kiosk QR, list of visits, visit detail.
│   │   ├── pdf.dart         Builds the printable visit summary + prescription PDF.
│   │   ├── sensor_test.dart Technician screen: run each sensor on its own and see raw values.
│   │   ├── serial.dart      Picks the right ESP32 link for the platform (web vs stub).
│   │   ├── serial_web.dart  Web Serial implementation (Chrome/Edge desktop).
│   │   ├── serial_stub.dart Placeholder for Android (USB-OTG not built yet).
│   │   └── theme.dart       Colours, fonts, page transitions (Apple-style look, light/dark/high contrast).
│   ├── android/             Android project (patient app build)
│   ├── web/                 Web shell (kiosk runs in Chrome)
│   └── test/                Flutter widget test
│
├── backend/                 FastAPI server
│   ├── requirements.txt
│   ├── manage.py            CLI: `init` (first setup), `migrate`, `demo` (demo data)
│   ├── alembic.ini
│   ├── migrations/          Alembic database migrations (schema history)
│   ├── app/
│   │   ├── main.py          FastAPI app. Staff login, kiosk session upload, QR report links,
│   │   │                    doctor session history and stats, all admin endpoints.
│   │   ├── patients.py      Patient register/login/visits, kiosk pairing QR, walk-in patients.
│   │   ├── consult.py       Doctor queue, consultation flow (AI questions, AI suggestion, save,
│   │   │                    finalise), medicine catalogue.
│   │   ├── ai.py            Google Gemini calls: summarise symptoms, next question, suggestion.
│   │   ├── auth.py          Password hashing (bcrypt), JWT tokens, the auth dependencies
│   │   │                    (Doctor, Admin, PatientDep, KioskDep).
│   │   ├── db.py            Database tables (SQLAlchemy models) and connection.
│   │   ├── scoring.py       Rule-based risk scoring (low / moderate / high + recommendations).
│   │   ├── serialize.py     Turns database rows into JSON for the API.
│   │   └── medicines.json   Seed list for the medicine catalogue.
│   └── tests/               pytest tests (API, full patient flow)
│
├── firmware/                ESP32 firmware (the real one used by the kiosk)
│   ├── platformio.ini       Two builds: `esp32dev` (real sensors) and `sim` (fake values)
│   └── src/main.cpp         Sensor drivers + JSON-lines serial protocol
│
├── sensor-tests/            Standalone bench test sketch to check sensors wiring, not used by the app
│   └── src/main.cpp
│
└── docs/superpowers/        Design spec and implementation plan for the patient flow
    ├── specs/2026-10-18-patient-flow-design.md
    └── plans/2026-10-18-patient-flow.md
```

---

## 3. How it works, step by step

### 3.1 A patient's visit

1. **Register (optional, once).** The patient installs the patient app and registers: name, date of birth, gender,
   phone, password.
2. **Identify at the kiosk.** The kiosk welcome screen shows a **pairing QR code** that changes every 2 minutes.
   - Patient scans it with the app → the kiosk sees who scanned it and says "Hello, *name*".
   - No app? Tap **Continue with phone number** and fill a short walk-in form. If that phone number registers in the
     app later, the patient gets all their old visits.
3. **Consent.** Patient agrees to the screening.
4. **Vitals.** The kiosk asks the ESP32 to measure each sensor in turn: SpO₂ + pulse, temperature, ECG.
   Weight, height and BP are simulated until their sensors are added. If the ESP32 isn't connected, values are
   simulated so the flow still works for demos.
5. **Symptoms by voice.** Patient picks Marathi / Hindi / English. The kiosk speaks "What are you feeling?",
   listens, and shows the text. The patient can edit or re-record. Voice audio is never stored.
6. **Upload + token.** The kiosk uploads the session. The server scores the risk, gives a **token number**
   (restarts at 1 every day, per kiosk), and puts the patient in the doctor's queue (`status = waiting`).
   In the background the AI translates and summarises the symptoms into English for the doctor.
   If the internet is down, the session is saved on the kiosk and uploaded automatically later.
7. **Doctor queue.** The doctor assigned to that kiosk sees the patient appear (name, age, gender, token, risk,
   vitals, symptom summary). If a kiosk has no assigned doctor, any doctor can see its queue.
8. **Consultation.** Doctor opens the patient. The AI asks **one question at a time** with multiple-choice
   answers plus an "Other" box. It adapts to the answers and stops when it is confident, or after 10 questions.
   The doctor can finish early.
9. **AI suggestion.** Likely conditions (with likelihood and reason), medicines **only from the clinic's medicine
   catalogue** with dose and days, tests to order, and red flags.
10. **Finalise.** Doctor edits diagnosis, notes, tests, follow-up date and prescription, then **Finalise**.
    Session becomes `done`, and a PDF can be printed. If the AI is down (no key, quota hit), the doctor
    just fills everything in manually.
11. **Patient app.** Patient sees every visit: vitals, ECG, diagnosis, prescription and PDF.

### 3.2 How the kiosk talks to the ESP32

The kiosk runs in Chrome/Edge and uses **Web Serial** (`app/lib/serial_web.dart`) to talk to the ESP32 over USB.
Each message is one JSON object per line, at 115200 baud. Full protocol is at the top of `firmware/src/main.cpp`.

```
App → ESP32   {"cmd":"hello"}
              {"cmd":"measure","stage":"spo2","seconds":15}
              {"cmd":"cancel"}

ESP32 → App   {"type":"hello","fw":"0.3","sim":false,"sensors":{"spo2":true,"temp":true,...}}
              {"type":"progress","stage":"spo2","elapsed":3}          once a second
              {"type":"ecg","samples":[...]}                          ECG only, streamed
              {"type":"result","stage":"spo2","values":{"spo2":98,"pulse":72,...}}
              {"type":"error","stage":"spo2","reason":"no_finger"}
```

The ESP32 sends **raw** values. The app applies the kiosk's calibration (weight factor, height mount, temperature
offset), which the admin sets per kiosk.

Hardware wiring:

| Sensor | Measures | Connection |
|---|---|---|
| MAX30102 | SpO₂, pulse | I2C (SDA 21, SCL 22), address 0x57 |
| MLX90614 | Temperature (non-contact) | I2C, address 0x5A |
| AD8232 | ECG | Signal GPIO34, leads-off LO+ 32, LO− 33 |
| VL53L1X | Height (planned) | I2C, address 0x29 |
| HX711 + load cell | Weight (planned) | not wired yet |

The firmware probes I2C at boot to see which sensors are present. The `sim` build returns fake values for any missing
sensor, so the whole app ↔ USB ↔ ESP32 path can be tested on a bare board.

### 3.3 How the backend is organised

- **Three kinds of callers, three kinds of auth** (all in `backend/app/auth.py`):
  - Kiosk devices send `X-Kiosk-Key: <key>`. The server stores only the SHA-256 of the key.
  - Staff (doctor, super admin) log in with username/password and get a JWT (12 h).
  - Patients log in and get a patient JWT (30 days). A staff token can't be used as a patient token, and the
    other way round.
- **Session upload is idempotent.** Every kiosk session has a `client_id` (random ID made on the kiosk).
  If the kiosk retries the same upload (e.g. after a network drop), the server returns the existing session
  instead of making a duplicate.
- **Risk scoring** (`scoring.py`) is simple threshold rules: BMI, SpO₂ < 94, pulse outside 50–100,
  temperature ≥ 37.5 °C, BP ≥ 130/80. 0 issues = low, 1–2 = moderate, 3+ = high. The same rules are copied
  in `app/lib/data.dart` (`scoreRisk`) so the kiosk can show a result while offline. The server's result wins.
- **AI** (`ai.py`) calls Google Gemini over plain HTTP with a JSON schema so the answer is always structured.
  Any failure raises `AIError`, the API returns 503, and the app lets the doctor continue by hand.
- **QR report link**: `/reports/{token}` is a signed (HMAC) link that expires after 30 days, so anyone holding
  the printed QR can view that one report without logging in.

### 3.4 Database tables (`backend/app/db.py`)

| Table | What it holds |
|---|---|
| `staff` | Doctors and super admins (username, bcrypt password hash, role, active) |
| `kiosks` | Each kiosk: name, hashed API key, settings/calibration JSON, assigned doctor, last seen |
| `patients` | Phone (unique), name, DOB, gender, password hash (empty = walk-in who never used the app) |
| `sessions` | One kiosk visit: risk, recommendations, symptoms (original + English), status, token number |
| `vital_readings` | One row per vital per session (weight, height, spo2, pulse, temp, sys, dia) |
| `ecg_recordings` | ECG samples + sample rate for a session |
| `kiosk_pairings` | The QR codes: one use, expire after 2 minutes |
| `consultations` | One per session: AI Q&A, AI suggestion, diagnosis, notes, tests, follow-up, finalised time |
| `medicines` | The medicine catalogue (seeded from `medicines.json`, doctors can add more) |
| `prescription_items` | Medicines prescribed in a consultation, with dose, days and instructions |

Patient identity is kept in its own table, apart from vitals.

### 3.5 Inside the Flutter app

- `Store` in `data.dart` is the single place that talks to the backend. Screens call methods like
  `store.login()`, `store.submit()`, `store.doctorQueue()`. It is a `ChangeNotifier`, so screens rebuild when it
  changes.
- Settings (server URL, kiosk key, tokens) are saved with `shared_preferences`.
- A kiosk device runs a timer that sends a heartbeat (shows "online" on the admin dashboard), refreshes kiosk
  settings, and retries any **pending** sessions that failed to upload.
- Speech: `speech_to_text` (listen) and `flutter_tts` (speak). QR: `qr_flutter` (show) and `mobile_scanner` (scan).
  PDF: `pdf` + `printing`.

---

## 4. Running it locally

### 4.1 Backend

Needs Python 3.11+. From `backend/`:

```powershell
python -m pip install --user -r requirements.txt

# First time only: writes .env (SECRET_KEY + DATABASE_URL), runs migrations, seeds medicines,
# creates the owner account and the first kiosk. Prints the kiosk API key ONCE: copy it.
python manage.py init --database-url "postgresql+psycopg://USER:PASSWORD@HOST/scanophy?sslmode=require"

python manage.py demo      # optional, dev only: demo doctor / patient / kiosk + sessions (logins in demo_logins.txt)

python -m uvicorn app.main:app --host 0.0.0.0 --port 8000
```

- API docs (try every endpoint in the browser): http://localhost:8000/docs
- Add `GEMINI_API_KEY=...` to `backend/.env` for the AI features (free key from aistudio.google.com).
  Without it everything works except AI, which returns 503. The free tier may use prompts for training,
  so use demo data only.
- Phones and the kiosk reach the server via the PC's LAN IP, e.g. `http://192.168.1.10:8000`
  (allow port 8000 in Windows Firewall).
- Tests: `python -m pytest -q` (uses SQLite, no real database needed).

More detail and the full endpoint table: [`backend/README.md`](backend/README.md).

### 4.2 Flutter app

Needs Flutter (Dart SDK ^3.11). From `app/`:

```powershell
flutter pub get

# Kiosk / doctor / admin (web, Chrome: needed for Web Serial)
flutter run -d chrome

# Patient app (Android)
flutter build apk --dart-define=APP=patient --dart-define=SERVER=http://192.168.x.x:8000
```

On first open the app asks for the **server URL** and, for a kiosk, the **kiosk API key**
(from `manage.py init`, or create a new kiosk in the admin dashboard). Leave the key empty on a staff device.

### 4.3 Firmware

Needs PlatformIO. From `firmware/`:

```powershell
python -m platformio run -e esp32dev -t upload   # real sensors
python -m platformio run -e sim -t upload        # fake values for missing sensors
python -m platformio device monitor              # see the serial output
```

Change `upload_port` / `monitor_port` in `platformio.ini` to your board's COM port.

---

## 5. Common tasks

| I want to… | Do this |
|---|---|
| Change the database schema | Edit `backend/app/db.py`, then `python -m alembic revision --autogenerate -m "what changed"` and `python manage.py migrate` |
| Add an API endpoint | Add it in the matching file (`main.py`, `patients.py` or `consult.py`), use `Doctor`, `Admin`, `PatientDep` or `KioskDep` for auth, add a test in `backend/tests/` |
| Call a new endpoint from the app | Add a method to `Store` in `app/lib/data.dart` and call it from the screen |
| Change risk rules | Edit `backend/app/scoring.py` **and** `scoreRisk()` in `app/lib/data.dart` so they stay the same |
| Change AI prompts | `backend/app/ai.py` |
| Add a sensor | Driver + `measure()` branch in `firmware/src/main.cpp`, then the stage in `kiosk.dart` / `data.dart` |
| Test sensors alone | `sensor-tests/` sketch, or the Sensor test screen in the app |

---

## 6. Not done yet

- Risk scoring is threshold rules, not a trained model.
- Weight, height and BP sensors aren't wired yet (simulated).
- Android USB-OTG serial isn't built, so the kiosk must run in Chrome/Edge on a PC.
- No SMS OTP: registering with a walk-in's phone number gets that walk-in's history.
- No login rate limiting and no HTTPS. Put it behind a TLS reverse proxy before exposing it beyond the LAN.
- Token numbers can repeat if two sessions from the same kiosk upload at the exact same moment.

## 7. Secrets

Never commit `backend/.env`, `*.db` files, or `demo_logins.txt`. They are in `.gitignore`. Each teammate runs
`python manage.py init` to make their own `.env`, or gets the values privately.
