# Scanophy patient flow: app pairing, voice symptoms, doctor queue, AI consultation

Date: 2026-10-18. Status: approved in chat.

## Flow

1. Patient registers once in the **patient app** (Android, same Flutter codebase, `--dart-define=APP=patient`):
   name, date of birth, gender, phone, password.
2. At the kiosk the start screen shows a **pairing QR** (rotates every 2 min). Patient scans it in the app; the kiosk
   polls and shows "Hello, <name>". No app → "Continue with phone number" walk-in form (phone, name, DOB, gender).
3. Consent → vitals: SpO₂/pulse, temperature, ECG from the ESP32 when connected (simulated otherwise); weight, height,
   BP simulated until their sensors exist.
4. Patient picks Marathi / Hindi / English; kiosk speaks "What are you feeling?" (flutter_tts) and transcribes
   (speech_to_text, `mr_IN` / `hi_IN` / `en_IN`). Text shown, editable, re-recordable.
5. Upload → session gets `status=waiting` and a daily **token number** per kiosk; kiosk shows "Token #N".
   Backend asks the AI (background task) to translate + summarise symptoms into English.
6. Doctor (the kiosk's assigned doctor) sees a **live queue** (2 s polling): name, age, gender, token, risk, vitals,
   symptom summary.
7. Doctor opens a patient → consultation. AI asks **one question at a time** with MCQ options + "Other" free text,
   adapting to answers; stops when it is confident or after 10, doctor can "Finish now".
8. AI **suggestion**: likely conditions (likelihood + reason), medicines **only from the medicine catalogue** with
   dose/days, tests, red flags.
9. Doctor edits diagnosis, notes, tests, follow-up date and prescription (catalogue search + custom medicine, which is
   added to the catalogue), then **Finalise** → session `done`, printable PDF. The AI never finalises.
10. Patient app shows every visit: vitals, ECG, diagnosis, prescription, PDF.

## Data (PostgreSQL on Neon, schema via Alembic)

- `patients` + `name`, `dob`, `gender`, `password_hash` (null = walk-in without app; registering with the same phone
  sets it and inherits history).
- `kiosks` + `doctor_id` (null = any doctor sees its queue).
- `sessions` + `symptoms` (original text), `language`, `symptoms_en`, `status` (`waiting|in_consultation|done`, null for
  anonymous), `token_no`.
- `kiosk_pairings`: `code` (pk, random), `kiosk_id`, `patient_id` (null until scanned), `expires_at`. One use, 2 min.
- `consultations` (1:1 session): `doctor_id`, `qa` JSON `[{q, options, a}]`, `ai_suggestion` JSON, `diagnosis`,
  `notes`, `tests` JSON, `follow_up` date, `finalized_at`.
- `medicines`: `name`, `strength`, `form`, `default_dose`, `default_days`, `added_by` (null = seeded).
- `prescription_items`: `consultation_id`, `medicine_id`, `dose`, `days`, `instructions`.
- Voice audio is never stored.

## API additions

- Patient (JWT with `typ=patient`; staff dependency rejects it): `POST /patient/register`, `POST /patient/login`,
  `GET /patient/me`, `POST /patient/pair {code}`, `GET /patient/visits`, `GET /patient/visits/{id}`.
- Kiosk: `POST /kiosk/pairings`, `GET /kiosk/pairings/{code}`, `POST /kiosk/patients` (walk-in upsert),
  `POST /kiosk/sessions` now takes `patient_id`, `symptoms`, `language` (replaces `phone`).
- Doctor: `GET /doctor/queue`, `POST /doctor/sessions/{id}/consultation` (start/resume),
  `POST /doctor/consultations/{id}/next {answer?}`, `POST /doctor/consultations/{id}/suggest`,
  `PUT /doctor/consultations/{id}` (save / finalise), `GET /medicines?q=`.
- Admin: `PUT /admin/kiosks/{id}/doctor`, `POST /admin/medicines`.

## AI

Google Gemini via REST (`httpx`), key `GEMINI_API_KEY`, model `GEMINI_MODEL` (default `gemini-2.5-flash`), JSON
responses enforced with `responseSchema`. Three calls: summarise symptoms, next question, suggestion. Any AI failure
(no key, quota, bad JSON) returns 503 and the doctor continues manually. Free tier may use prompts for training:
demo data only.

## Out of scope now

Weight/height/BP hardware, Android USB-OTG serial, SMS OTP, external drug API, thermal printer, more languages,
UI restyle (after the Apple HIG skill is installed).

## Testing

Backend pytest covers patient auth isolation, pairing expiry/one-use, queue scoping, consultation flow and
finalisation with the AI function stubbed. Flutter: `flutter analyze`, existing widget tests, web build.
