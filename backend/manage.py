"""Setup commands.

  python manage.py init [--database-url URL]   create .env, migrate, seed medicines, owner account and first kiosk
  python manage.py migrate                     apply database migrations (alembic upgrade head) + seed medicines
  python manage.py demo                        DEV ONLY: demo owner/doctor/patient/kiosk + synthetic sessions (logins -> demo_logins.txt)
"""
import argparse
import getpass
import json
import math
import random
import secrets
import sys
import uuid
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).parent
ENV = ROOT / ".env"


def migrate(_=None):
    from alembic import command
    from alembic.config import Config
    from sqlalchemy import func, select

    from app.db import Medicine, SessionLocal

    command.upgrade(Config(str(ROOT / "alembic.ini")), "head")
    with SessionLocal() as db:
        if not db.scalar(select(func.count()).select_from(Medicine)):
            meds = json.loads((ROOT / "app" / "medicines.json").read_text(encoding="utf-8"))
            db.add_all(Medicine(name=n, strength=s, form=f, default_dose=d, default_days=days) for n, s, f, d, days in meds)
            db.commit()
            print(f"seeded {len(meds)} medicines")


def init(args):
    if not ENV.exists():
        ENV.write_text(f"SECRET_KEY={secrets.token_urlsafe(48)}\nDATABASE_URL={args.database_url}\n")
        print(f"wrote {ENV}")
    from sqlalchemy import select

    from app.auth import hash_pw, sha256
    from app.db import Kiosk, SessionLocal, Staff
    from app.main import KioskSettings

    migrate()
    with SessionLocal() as db:
        if db.scalar(select(Staff).where(Staff.role == "super_admin")):
            print("super admin already exists, skipping owner/kiosk creation")
            return
        pw = getpass.getpass("Choose owner password (min 8 chars): ")
        if len(pw) < 8 or len(pw.encode()) > 72:
            sys.exit("password must be 8-72 bytes")
        db.add(Staff(name="System Owner", username="owner", password_hash=hash_pw(pw), role="super_admin"))
        key = secrets.token_urlsafe(32)
        db.add(Kiosk(name="Scanophy Kiosk #1", api_key_hash=sha256(key), settings=KioskSettings(kiosk_name="Scanophy Kiosk #1").model_dump()))
        db.commit()
    print("owner account: username 'owner'")
    print(f"kiosk API key (shown once, put it in the kiosk app): {key}")


DEMO_PATIENTS = [
    # phone, name, dob, gender, app password (None = walk-in), what they told the kiosk
    ("9876543210", "Rahul Patil", date(1990, 5, 14), "male", "patient123",
     ("mr", "मला तीन दिवसांपासून ताप आहे आणि अंग दुखत आहे, थोडा खोकला पण आहे")),
    ("9822012345", "Sunita Sharma", date(1968, 11, 2), "female", None,
     ("hi", "सीने में हल्का दर्द है और सीढ़ियाँ चढ़ते समय सांस फूलती है")),
    ("9011122233", "Amit Deshmukh", date(2001, 1, 23), "male", None,
     ("en", "Headache since morning and burning in the stomach after meals")),
    ("9765432109", "Priya Kulkarni", date(1995, 8, 9), "female", None,
     ("en", "Sore throat and runny nose for two days")),
]


def demo(_):
    from sqlalchemy import select

    from app.auth import hash_pw, sha256
    from app.db import Kiosk, Patient, ScreeningSession, SessionLocal, Staff, now
    from app.main import KioskSettings, SessionIn, upload_session

    rng = random.Random(7)
    around = lambda base, spread: base + (rng.random() * 2 - 1) * spread  # noqa: E731

    class NoTasks:  # demo symptoms are summarised when the doctor opens the consultation
        def add_task(self, *a, **k):
            pass

    migrate()
    logins = []
    with SessionLocal() as db:
        # Dev-only accounts; never run `demo` against a real deployment.
        if not db.scalar(select(Staff).where(Staff.role == "super_admin")):
            db.add(Staff(name="Demo Owner", username="demo_owner", password_hash=hash_pw("owner1234"), role="super_admin"))
            logins.append("super admin: demo_owner / owner1234")
        if not db.scalar(select(Staff).where(Staff.username == "doctor")):
            db.add(Staff(name="Dr. Demo", username="doctor", password_hash=hash_pw("doctor123"), role="doctor"))
            logins.append("doctor: doctor / doctor123")
        kiosk = db.scalar(select(Kiosk).order_by(Kiosk.id))
        if not kiosk:
            key = secrets.token_urlsafe(32)
            kiosk = Kiosk(name="Demo Kiosk", api_key_hash=sha256(key), settings=KioskSettings(kiosk_name="Demo Kiosk").model_dump())
            db.add(kiosk)
            db.flush()
            logins.append(f"kiosk API key: {key}")
        patients = []
        for phone, name, dob, gender, pw, _said in DEMO_PATIENTS:
            p = db.scalar(select(Patient).where(Patient.phone == phone))
            if not p:
                p = Patient(phone=phone, name=name, dob=dob, gender=gender, password_hash=pw and hash_pw(pw))
                db.add(p)
                if pw:
                    logins.append(f"patient app: {phone} / {pw}")
            patients.append(p)
        db.commit()
        for i in range(12):
            # Newest 4 sessions stay in the doctor's queue; older ones are past visits.
            at = now() - (timedelta(minutes=10 * i) if i < 4 else timedelta(days=i, hours=rng.randint(0, 6)))
            p, said = patients[i % len(patients)], DEMO_PATIENTS[i % len(DEMO_PATIENTS)][5]
            v = {
                "weight": round(around(68, 14), 1), "height": round(around(165, 12), 1),
                "spo2": min(100, round(around(97, 3))), "pulse": round(around(78, 18)),
                "temp": round(around(37.2, 1.0), 1), "sys": round(around(124, 20)), "dia": round(around(80, 12)),
            }
            period = 60 / v["pulse"]
            g = lambda t, c, w, a: a * math.exp(-(((t - c) / w) ** 2))  # noqa: E731
            ecg = []
            for n in range(250 * 10):
                t = (n / 250) % period / period
                ecg.append(round(g(t, .2, .025, .12) - g(t, .37, .008, .15) + g(t, .4, .01, 1) - g(t, .43, .008, .25) + g(t, .65, .04, .3) + (rng.random() - .5) * .04, 3))
            body = SessionIn(
                client_id=str(uuid.uuid4()), captured_at=at, patient_id=p.id, language=said[0], symptoms=said[1],
                readings=[{"vital": k, "value": x, "captured_at": at} for k, x in v.items()],
                ecg={"sample_rate": 250, "samples": ecg},
            )
            r = upload_session(body, kiosk, db, NoTasks())
            if i >= 4:  # past visits: closed without a consultation
                past = db.get(ScreeningSession, r["id"])
                past.status, past.token_no = "done", None
        db.commit()
    print("added 12 demo sessions (4 waiting in the doctor queue)")
    if logins:
        out = ROOT / "demo_logins.txt"
        with out.open("a", encoding="utf-8") as f:
            f.write("\n".join(logins) + "\n")
        print(f"demo logins written to {out}")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(required=True)
    i = sub.add_parser("init")
    i.add_argument("--database-url", default="sqlite:///./scanophy.db")
    i.set_defaults(fn=init)
    sub.add_parser("migrate").set_defaults(fn=migrate)
    sub.add_parser("demo").set_defaults(fn=demo)
    a = p.parse_args()
    a.fn(a)
