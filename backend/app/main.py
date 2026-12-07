import hmac
import os
import secrets
from datetime import datetime, timedelta
from typing import Annotated, Literal

from fastapi import BackgroundTasks, Depends, FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from pydantic import AwareDatetime, BaseModel, Field, field_validator
from sqlalchemy import func, or_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from . import consult, patients, scoring
from .auth import Admin, Db, Doctor, KioskDep, check_pw, current_staff, hash_pw, iso, make_token, sha256, sign
from .db import EcgRecording, Kiosk, Patient, ScreeningSession, Staff, VitalReading, now
from .serialize import patient_out, session_out

REPORT_TTL = timedelta(days=30)

app = FastAPI(title="Scanophy API", version="1.1")
# Bearer tokens, no cookies, so a wildcard origin does not expose sessions. Narrow via CORS_ORIGINS in production.
app.add_middleware(
    CORSMiddleware,
    allow_origins=os.environ.get("CORS_ORIGINS", "*").split(","),
    allow_methods=["*"],
    allow_headers=["*"],
)
app.include_router(patients.router)
app.include_router(consult.router)

Vital = Literal["weight", "height", "spo2", "pulse", "temp", "sys", "dia"]
Role = Literal["doctor", "super_admin"]


def report_token(session_id: int) -> str:
    exp = int((now() + REPORT_TTL).timestamp())
    return f"{session_id}.{exp}.{sign(f'{session_id}.{exp}')}"


# ---------- schemas ----------

class KioskSettings(BaseModel):
    kiosk_name: str = Field("Scanophy Kiosk", min_length=1, max_length=100)
    allow_skip: bool = True
    spo2_seconds: int = Field(15, ge=5, le=60)
    ecg_seconds: int = Field(30, ge=5, le=60)
    weight_factor: float = Field(1.0, ge=0.5, le=1.5)
    height_mount_cm: float = Field(210, ge=150, le=250)
    temp_offset: float = Field(0.0, ge=-3, le=3)
    stable_tolerance: float = Field(0.2, ge=0.05, le=2)


class LoginIn(BaseModel):
    username: str = Field(max_length=50)
    password: str = Field(max_length=200)


class ReadingIn(BaseModel):
    vital: Vital
    value: float = Field(ge=0, le=500)
    captured_at: AwareDatetime


class EcgIn(BaseModel):
    sample_rate: int = Field(ge=50, le=1000)
    samples: list[float] = Field(max_length=60_000)


class SessionIn(BaseModel):
    client_id: str = Field(min_length=8, max_length=64)
    captured_at: AwareDatetime
    patient_id: int | None = None  # from QR pairing or walk-in registration; None = anonymous
    readings: list[ReadingIn] = Field(max_length=7)
    symptoms: str | None = Field(None, max_length=2000)
    language: Literal["mr", "hi", "en"] | None = None
    ecg: EcgIn | None = None

    @field_validator("readings")
    @classmethod
    def unique_vitals(cls, v: list[ReadingIn]) -> list[ReadingIn]:
        if len({r.vital for r in v}) != len(v):
            raise ValueError("duplicate vital")
        return v


class StaffIn(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    username: str = Field(pattern=r"^[a-z0-9_.]{3,50}$")
    password: str = Field(min_length=8, max_length=72)
    role: Role


class StaffPatch(BaseModel):
    name: str | None = Field(None, min_length=1, max_length=100)
    password: str | None = Field(None, min_length=8, max_length=72)
    role: Role | None = None
    active: bool | None = None


class KioskIn(BaseModel):
    name: str = Field(min_length=1, max_length=100)


# ---------- serializers ----------

def staff_out(s: Staff) -> dict:
    return {"id": s.id, "name": s.name, "username": s.username, "role": s.role, "active": s.active}


def kiosk_out(k: Kiosk) -> dict:
    return {"id": k.id, "name": k.name, "last_seen": iso(k.last_seen), "doctor_id": k.doctor_id,
            "settings": KioskSettings(**k.settings).model_dump()}


def masked(phone: str | None) -> str | None:
    return phone and f"••••••{phone[-4:]}"


# ---------- routes ----------

@app.get("/health")
def health():
    return {"ok": True}


@app.post("/auth/login")
def login(body: LoginIn, db: Db):
    staff = db.scalar(select(Staff).where(Staff.username == body.username.strip()))
    ok = check_pw(body.password, staff.password_hash if staff else None)
    if not staff or not ok or not staff.active:
        raise HTTPException(401, "Invalid username or password")
    # ponytail: no login rate limit; add one (or fail2ban on the proxy) before exposing publicly.
    return {"token": make_token(staff.id, "staff"), "staff": staff_out(staff)}


@app.get("/me")
def me(staff: Annotated[Staff, Depends(current_staff)]):
    return staff_out(staff)


# Kiosk device API (X-Kiosk-Key header)

@app.get("/kiosk/me")
def kiosk_me(kiosk: KioskDep):
    return kiosk_out(kiosk)


@app.post("/kiosk/sessions", status_code=201)
def upload_session(body: SessionIn, kiosk: KioskDep, db: Db, tasks: BackgroundTasks):
    existing = db.scalar(select(ScreeningSession).where(ScreeningSession.client_id == body.client_id))
    if existing is None:
        risk, recs = scoring.score({r.vital: r.value for r in body.readings})
        patient = db.get(Patient, body.patient_id) if body.patient_id else None
        if body.patient_id and not patient:
            raise HTTPException(422, "Unknown patient")
        symptoms = (body.symptoms or "").strip() or None
        s = ScreeningSession(
            client_id=body.client_id, kiosk_id=kiosk.id, patient=patient, captured_at=body.captured_at,
            risk=risk, recommendations=recs, symptoms=symptoms, language=body.language if symptoms else None,
            status="waiting" if patient else None, token_no=_next_token(kiosk.id, db) if patient else None,
            readings=[VitalReading(vital=r.vital, value=r.value, captured_at=r.captured_at) for r in body.readings],
            ecg=EcgRecording(sample_rate=body.ecg.sample_rate, samples=body.ecg.samples) if body.ecg and body.ecg.samples else None,
        )
        db.add(s)
        try:
            db.commit()
            existing = s
            if symptoms:
                tasks.add_task(consult.summarise_session, s.id)
        except IntegrityError:  # concurrent retry of the same client_id won the race
            db.rollback()
            existing = db.scalar(select(ScreeningSession).where(ScreeningSession.client_id == body.client_id))
    if existing is None or existing.kiosk_id != kiosk.id:
        raise HTTPException(409, "client_id already used")
    return {**session_out(existing), "report_token": report_token(existing.id)}


def _next_token(kiosk_id: int, db: Session) -> int:
    """Queue number, restarting at 1 each (server-local) day. ponytail: count+1 can repeat under concurrent uploads."""
    day_start = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0)
    return 1 + db.scalar(select(func.count()).select_from(ScreeningSession).where(
        ScreeningSession.kiosk_id == kiosk_id, ScreeningSession.token_no.is_not(None),
        ScreeningSession.received_at >= day_start))


@app.get("/reports/{token}")
def report(token: str, db: Db):
    """Public, signed, time-limited report link encoded in the printed QR (SRS 4.4)."""
    try:
        sid, exp, sig = token.split(".")
        valid = hmac.compare_digest(sig, sign(f"{sid}.{exp}")) and int(exp) > now().timestamp()
    except ValueError:
        valid = False
    s = db.get(ScreeningSession, int(sid)) if valid else None
    if not s:
        raise HTTPException(404, "Report not found or link expired")
    return {**session_out(s, ecg=True), "disclaimer": "Screening result only, not a medical diagnosis."}


# Doctor dashboard

def _identified(q: str | None, risk: str | None):
    stmt = select(ScreeningSession).join(Patient)
    if risk:
        stmt = stmt.where(ScreeningSession.risk == risk)
    if q:
        stmt = stmt.where(or_(Patient.phone.contains(q), Patient.name.ilike(f"%{q}%"),
                              ScreeningSession.id == int(q) if q.isdigit() else False))
    return stmt


@app.get("/doctor/stats")
def doctor_stats(_: Doctor, db: Db, today_start: datetime | None = None):
    base = select(func.count()).select_from(ScreeningSession).where(ScreeningSession.patient_id.is_not(None))
    today_start = today_start or now().replace(hour=0, minute=0, second=0, microsecond=0)
    return {
        "sessions": db.scalar(base),
        "patients": db.scalar(select(func.count(func.distinct(ScreeningSession.patient_id)))),
        "high_risk": db.scalar(base.where(ScreeningSession.risk == "high")),
        "today": db.scalar(base.where(ScreeningSession.captured_at >= today_start)),
    }


@app.get("/doctor/sessions")
def doctor_sessions(
    _: Doctor, db: Db, q: str | None = None, risk: Literal["low", "moderate", "high"] | None = None,
    limit: int = Query(50, ge=1, le=200), offset: int = Query(0, ge=0),
):
    stmt = _identified(q, risk)
    total = db.scalar(select(func.count()).select_from(stmt.subquery()))
    rows = db.scalars(stmt.order_by(ScreeningSession.captured_at.desc()).limit(limit).offset(offset))
    return {"total": total, "items": [session_out(s, patient=patient_out(s.patient)) for s in rows]}


@app.get("/doctor/sessions/{session_id}")
def doctor_session(session_id: int, _: Doctor, db: Db):
    s = db.get(ScreeningSession, session_id, options=[selectinload(ScreeningSession.ecg)])
    if not s or not s.patient:  # anonymous sessions are not retrievable by doctors (SRS 5.5)
        raise HTTPException(404, "Session not found")
    history = db.scalars(
        select(ScreeningSession).where(ScreeningSession.patient_id == s.patient_id)
        .order_by(ScreeningSession.captured_at.desc()).limit(50)
    )
    return {**session_out(s, ecg=True, patient=patient_out(s.patient)), "history": [session_out(h) for h in history]}


# Super admin (owner) console

@app.get("/admin/overview")
def overview(_: Admin, db: Db, today_start: datetime | None = None):
    today_start = today_start or now().replace(hour=0, minute=0, second=0, microsecond=0)
    count = lambda *w: db.scalar(select(func.count()).select_from(ScreeningSession).where(*w))  # noqa: E731
    recent = db.scalars(select(ScreeningSession).order_by(ScreeningSession.captured_at.desc()).limit(8))
    return {
        "sessions": count(),
        "today": count(ScreeningSession.captured_at >= today_start),
        "identified": count(ScreeningSession.patient_id.is_not(None)),
        "risk": {r: count(ScreeningSession.risk == r) for r in ("low", "moderate", "high")},
        "active_staff": db.scalar(select(func.count()).select_from(Staff).where(Staff.active)),
        "kiosks": [kiosk_out(k) for k in db.scalars(select(Kiosk).order_by(Kiosk.id))],
        # Owner sees activity, not patient identity.
        "recent": [session_out(s, patient={"phone": masked(s.patient and s.patient.phone)}) for s in recent],
    }


@app.get("/admin/staff")
def list_staff(_: Admin, db: Db):
    return [staff_out(s) for s in db.scalars(select(Staff).order_by(Staff.id))]


@app.post("/admin/staff", status_code=201)
def create_staff(body: StaffIn, _: Admin, db: Db):
    s = Staff(name=body.name, username=body.username, password_hash=hash_pw(body.password), role=body.role)
    db.add(s)
    try:
        db.commit()
    except IntegrityError:
        raise HTTPException(409, "Username already exists")
    return staff_out(s)


def _get_staff(staff_id: int, db: Session) -> Staff:
    s = db.get(Staff, staff_id)
    if not s:
        raise HTTPException(404, "Staff not found")
    return s


@app.patch("/admin/staff/{staff_id}")
def update_staff(staff_id: int, body: StaffPatch, me: Admin, db: Db):
    s = _get_staff(staff_id, db)
    # Owner can't lock themselves out, so at least one active super admin always remains.
    if s.id == me.id and (body.active is False or body.role not in (None, "super_admin")):
        raise HTTPException(400, "You cannot disable or demote your own account")
    if body.name is not None:
        s.name = body.name
    if body.password is not None:
        s.password_hash = hash_pw(body.password)
    if body.role is not None:
        s.role = body.role
    if body.active is not None:
        s.active = body.active
    db.commit()
    return staff_out(s)


@app.delete("/admin/staff/{staff_id}", status_code=204)
def delete_staff(staff_id: int, me: Admin, db: Db):
    s = _get_staff(staff_id, db)
    if s.id == me.id:
        raise HTTPException(400, "You cannot delete your own account")
    db.delete(s)
    db.commit()


@app.get("/admin/kiosks")
def list_kiosks(_: Admin, db: Db):
    return [kiosk_out(k) for k in db.scalars(select(Kiosk).order_by(Kiosk.id))]


@app.post("/admin/kiosks", status_code=201)
def create_kiosk(body: KioskIn, _: Admin, db: Db):
    key = secrets.token_urlsafe(32)
    k = Kiosk(name=body.name, api_key_hash=sha256(key), settings=KioskSettings(kiosk_name=body.name).model_dump())
    db.add(k)
    db.commit()
    return {**kiosk_out(k), "api_key": key}  # shown once, only the hash is stored


class KioskDoctorIn(BaseModel):
    doctor_id: int | None


@app.put("/admin/kiosks/{kiosk_id}/doctor")
def set_kiosk_doctor(kiosk_id: int, body: KioskDoctorIn, _: Admin, db: Db):
    k = db.get(Kiosk, kiosk_id)
    if not k:
        raise HTTPException(404, "Kiosk not found")
    if body.doctor_id is not None:
        d = db.get(Staff, body.doctor_id)
        if not d or d.role != "doctor":
            raise HTTPException(422, "Not a doctor")
    k.doctor_id = body.doctor_id
    db.commit()
    return kiosk_out(k)


@app.put("/admin/kiosks/{kiosk_id}/settings")
def update_kiosk_settings(kiosk_id: int, body: KioskSettings, _: Admin, db: Db):
    k = db.get(Kiosk, kiosk_id)
    if not k:
        raise HTTPException(404, "Kiosk not found")
    k.settings = body.model_dump()
    k.name = body.kiosk_name
    db.commit()
    return kiosk_out(k)
