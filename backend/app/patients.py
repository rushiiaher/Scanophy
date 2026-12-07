"""Patient app accounts, kiosk QR pairing and walk-in registration."""
import secrets
from datetime import date, timedelta
from typing import Literal

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field, field_validator
from sqlalchemy import delete, select
from sqlalchemy.orm import selectinload

from .auth import Db, KioskDep, PatientDep, check_pw, hash_pw, iso, make_token
from .db import KioskPairing, Patient, ScreeningSession, now
from .serialize import consultation_out, patient_out, session_out

router = APIRouter()
PAIRING_TTL = timedelta(seconds=120)
PHONE = r"^[6-9]\d{9}$"


class PatientIn(BaseModel):
    phone: str = Field(pattern=PHONE)
    name: str = Field(min_length=1, max_length=100)
    dob: date
    gender: Literal["male", "female", "other"]

    @field_validator("name")
    @classmethod
    def strip(cls, v: str) -> str:
        if not v.strip():
            raise ValueError("name required")
        return v.strip()

    @field_validator("dob")
    @classmethod
    def plausible(cls, v: date) -> date:
        if not date(1900, 1, 1) <= v <= date.today():
            raise ValueError("invalid date of birth")
        return v


class RegisterIn(PatientIn):
    password: str = Field(min_length=6, max_length=72)


class PatientLoginIn(BaseModel):
    phone: str = Field(max_length=15)
    password: str = Field(max_length=200)


class PairIn(BaseModel):
    code: str = Field(max_length=64)


def _auth_out(p: Patient) -> dict:
    return {"token": make_token(p.id, "patient"), "patient": patient_out(p)}


@router.post("/patient/register", status_code=201)
def register(body: RegisterIn, db: Db):
    p = db.scalar(select(Patient).where(Patient.phone == body.phone))
    if p and p.password_hash:
        raise HTTPException(409, "This phone number is already registered, please log in")
    # A walk-in with this phone gets its kiosk history attached to the new account.
    # ponytail: no OTP, so anyone knowing a walk-in's number can claim it; add SMS OTP before real use.
    if not p:
        p = Patient(phone=body.phone)
        db.add(p)
    p.name, p.dob, p.gender, p.password_hash = body.name, body.dob, body.gender, hash_pw(body.password)
    db.commit()
    return _auth_out(p)


@router.post("/patient/login")
def patient_login(body: PatientLoginIn, db: Db):
    p = db.scalar(select(Patient).where(Patient.phone == body.phone.strip()))
    if not check_pw(body.password, p.password_hash if p else None):
        raise HTTPException(401, "Wrong phone number or password")
    return _auth_out(p)


@router.get("/patient/me")
def patient_me(p: PatientDep):
    return patient_out(p)


@router.post("/patient/pair")
def pair(body: PairIn, p: PatientDep, db: Db):
    pairing = db.get(KioskPairing, body.code.strip())
    if not pairing or pairing.patient_id is not None or _expired(pairing):
        raise HTTPException(404, "This QR code has expired. Scan the new one on the kiosk screen.")
    pairing.patient_id = p.id
    db.commit()
    return {"ok": True}


def _visit(s: ScreeningSession, ecg: bool = False) -> dict:
    c = s.consultation
    return {**session_out(s, ecg=ecg), "consultation": consultation_out(c) if c and c.finalized_at else None}


@router.get("/patient/visits")
def visits(p: PatientDep, db: Db):
    rows = db.scalars(select(ScreeningSession).where(ScreeningSession.patient_id == p.id)
                      .options(selectinload(ScreeningSession.consultation)).order_by(ScreeningSession.captured_at.desc()))
    return [_visit(s) for s in rows]


@router.get("/patient/visits/{session_id}")
def visit(session_id: int, p: PatientDep, db: Db):
    s = db.get(ScreeningSession, session_id)
    if not s or s.patient_id != p.id:
        raise HTTPException(404, "Visit not found")
    return {**_visit(s, ecg=True), "patient": patient_out(p)}


# ---------- kiosk side ----------

def _expired(pairing: KioskPairing) -> bool:
    exp = pairing.expires_at if pairing.expires_at.tzinfo else pairing.expires_at.replace(tzinfo=now().tzinfo)
    return exp <= now()


@router.post("/kiosk/pairings", status_code=201)
def new_pairing(kiosk: KioskDep, db: Db):
    db.execute(delete(KioskPairing).where(KioskPairing.kiosk_id == kiosk.id, KioskPairing.expires_at < now() - PAIRING_TTL))
    pairing = KioskPairing(code=secrets.token_urlsafe(16), kiosk_id=kiosk.id, expires_at=now() + PAIRING_TTL)
    db.add(pairing)
    db.commit()
    return {"code": pairing.code, "qr": f"scanophy:pair:{pairing.code}", "expires_at": iso(pairing.expires_at)}


@router.get("/kiosk/pairings/{code}")
def pairing_status(code: str, kiosk: KioskDep, db: Db):
    pairing = db.get(KioskPairing, code)
    if not pairing or pairing.kiosk_id != kiosk.id:
        raise HTTPException(404, "Unknown pairing")
    p = db.get(Patient, pairing.patient_id) if pairing.patient_id else None
    return {"patient": patient_out(p), "expired": p is None and _expired(pairing)}


@router.post("/kiosk/patients")
def walk_in(body: PatientIn, _: KioskDep, db: Db):
    """Walk-in without the app. An existing record for the phone is reused unchanged (the kiosk can't edit identities)."""
    p = db.scalar(select(Patient).where(Patient.phone == body.phone))
    existing = p is not None
    if not p:
        p = Patient(phone=body.phone, name=body.name, dob=body.dob, gender=body.gender)
        db.add(p)
        db.commit()
    return {"patient": patient_out(p), "existing": existing}


