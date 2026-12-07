# Scanophy backend

FastAPI + SQLAlchemy + Alembic. PostgreSQL (Neon project `scanophy` or local PG 18); SQLite for tests.

## Setup (PowerShell, from `main/backend`)

```powershell
python -m pip install --user -r requirements.txt

# First time only: writes .env (SECRET_KEY + DATABASE_URL), migrates, seeds medicines, owner account and first kiosk.
# Prints the kiosk API key once: copy it into the kiosk app's Device setup.
python manage.py init --database-url "postgresql+psycopg://USER:PASSWORD@HOST/scanophy?sslmode=require"

python manage.py migrate   # after pulling schema changes (alembic upgrade head + medicine seed)
python manage.py demo      # optional, DEV ONLY: demo doctor/patient/kiosk + sessions (logins -> demo_logins.txt)

python -m uvicorn app.main:app --host 0.0.0.0 --port 8000
```

`.env` also takes `GEMINI_API_KEY` (free key from aistudio.google.com) and optional `GEMINI_MODEL`
(default `gemini-flash-latest`, an alias that follows the current Flash model). Without a key everything works except the AI helpers, which return 503.
The free Gemini tier may use prompts for training: demo data only.

Schema changes: edit `app/db.py`, then `python -m alembic revision --autogenerate -m "what changed"` and
`python manage.py migrate`.

API docs: http://localhost:8000/docs. Phones and the kiosk reach the server on the PC's LAN IP,
e.g. `http://192.168.1.10:8000` (allow port 8000 through Windows Firewall).

Tests: `python -m pytest -q`

## API

| Who | Auth | Endpoints |
|---|---|---|
| Kiosk device | `X-Kiosk-Key` header | `GET /kiosk/me`, `POST /kiosk/pairings`, `GET /kiosk/pairings/{code}`, `POST /kiosk/patients` (walk-in), `POST /kiosk/sessions` (idempotent on `client_id`, takes `patient_id`, `symptoms`, `language`) |
| Patient app | Bearer JWT (`typ=patient`) | `POST /patient/register`, `POST /patient/login`, `GET /patient/me`, `POST /patient/pair`, `GET /patient/visits[/{id}]` |
| Doctor | Bearer JWT | `GET /doctor/queue`, `POST /doctor/sessions/{id}/consultation`, `POST /doctor/consultations/{id}/next`, `.../suggest`, `PUT /doctor/consultations/{id}`, `GET /medicines?q=`, `GET /doctor/stats`, `GET /doctor/sessions[/{id}]` |
| Super admin | Bearer JWT | `GET /admin/overview`, `/admin/staff` CRUD, `/admin/kiosks` list/create, `PUT /admin/kiosks/{id}/settings`, `PUT /admin/kiosks/{id}/doctor`, `GET/POST /admin/medicines` |
| Anyone with link | HMAC-signed token | `GET /reports/{token}` (QR report, 30-day expiry) |
| Staff | none | `POST /auth/login`, `GET /me` |

## Not done yet
- Risk scoring is threshold rules (`app/scoring.py`), not a trained model.
- No SMS OTP: a patient registering with a walk-in's phone number gets that walk-in's history.
- No login rate limiting; no HTTPS (put it behind a TLS reverse proxy before exposing it beyond the LAN).
