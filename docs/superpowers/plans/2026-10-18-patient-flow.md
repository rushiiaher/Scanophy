# Patient Flow Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Implement `docs/superpowers/specs/2026-10-18-patient-flow-design.md`.

**Architecture:** Extend the FastAPI backend (`main/backend/app`) and the single Flutter app (`main/app/lib`).
Patient app = same codebase built with `--dart-define=APP=patient`. AI = Gemini REST behind the backend.

**Tech Stack:** FastAPI, SQLAlchemy 2, Alembic, PostgreSQL 18 (Neon), httpx; Flutter 3 (web + Android),
qr_flutter, mobile_scanner, speech_to_text, flutter_tts, pdf, printing.

## Global Constraints

- Gemini key only in `backend/.env` (`GEMINI_API_KEY`), never in the app.
- AI failure must never block the doctor: every AI endpoint returns 503 on failure, UI continues manually.
- Patient tokens carry `typ=patient` and are rejected by staff endpoints (and vice versa).
- Pairing codes: random, single use, expire after 120 s.
- Languages: `mr`, `hi`, `en`.
- Tests: `cd main/backend && python -m pytest -q`; app: `flutter analyze`, `flutter test`, `flutter build web`.

---

### Task 1: Schema + Alembic + medicine seed
**Files:** modify `backend/app/db.py`, `backend/manage.py`, `backend/requirements.txt`, `backend/tests/test_api.py`;
create `backend/alembic.ini`, `backend/migrations/` (env.py, script.py.mako, versions/0001_initial.py),
`backend/app/medicines.json`.
- [ ] Add columns/tables from the spec to `db.py`; drop import-time `create_all` from `main.py` (tests call
      `Base.metadata.create_all` themselves; deployments run `alembic upgrade head`).
- [ ] `manage.py init|demo` run `alembic upgrade head` and seed medicines when the table is empty.
- [ ] Autogenerate `0001_initial`, run `alembic upgrade head` against Neon, run `manage.py demo`.
- [ ] Tests still pass.

### Task 2: Patient auth, pairing, walk-in, upload changes
**Files:** create `backend/app/patients.py` (APIRouter); modify `backend/app/main.py`; test `backend/tests/test_flow.py`.
**Produces:** endpoints in spec "Patient" + "Kiosk" lists; `session_out` gains `patient`, `symptoms`, `symptoms_en`,
`status`, `token_no`.
- [ ] Tests: register/login/me; staff endpoint rejects patient token; pairing claim → kiosk sees patient; expired and
      reused codes rejected; walk-in upsert returns existing patient; upload with `patient_id` gives `status=waiting`,
      `token_no` 1 then 2.

### Task 3: AI module + doctor queue + consultation
**Files:** create `backend/app/ai.py`, `backend/app/consult.py`; test `backend/tests/test_flow.py`.
**Produces:** `ai.summarise(text, lang) -> str`, `ai.next_question(ctx, qa) -> {done, question, options}`,
`ai.suggest(ctx, qa, catalogue) -> {conditions, medicines, tests, red_flags}`; all raise `ai.AIError`.
- [ ] Tests with `ai` functions monkeypatched: queue scoped to kiosk doctor; start → in_consultation; next/answer loop
      caps at 10; suggest keeps only catalogue medicine ids; finalise with custom medicine adds it to catalogue and sets
      session done; AIError → 503; patient visits show finalised prescription.

### Task 4: App data layer + ESP32 singleton + kiosk flow
**Files:** modify `app/lib/data.dart`, `app/lib/serial_web.dart`, `app/lib/serial_stub.dart`, `app/lib/serial.dart`,
`app/lib/kiosk.dart`, `app/lib/sensor_test.dart`, `app/pubspec.yaml`.
- [ ] Store methods for new endpoints; global `esp32` link (`connected`, `reconnect()` via `getPorts`).
- [ ] Welcome = pairing QR + walk-in button; measure uses ESP32 for spo2/temp/ecg when connected; symptom screen
      (language, TTS, STT, editable); token screen.

### Task 5: Doctor queue + consultation UI, admin doctor/medicines, PDF
**Files:** modify `app/lib/doctor.dart`, `app/lib/admin.dart`; create `app/lib/consult.dart`, `app/lib/pdf.dart`.

### Task 6: Patient app
**Files:** create `app/lib/patient.dart`; modify `app/lib/main.dart`, Android manifest (camera, internet).
- [ ] Register/login, scan QR → pair, visits list + detail + PDF.

### Task 7: Verify end to end, update README + memory.
