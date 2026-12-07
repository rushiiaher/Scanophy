"""Passwords, tokens and the FastAPI auth dependencies shared by every router."""
import hashlib
import hmac
import os
import secrets
from datetime import datetime, timedelta, timezone
from typing import Annotated

import bcrypt
import jwt
from fastapi import Depends, Header, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select
from sqlalchemy.orm import Session

from .db import Kiosk, Patient, Staff, get_db, now

SECRET_KEY = os.environ.get("SECRET_KEY") or ""
if len(SECRET_KEY) < 32:
    raise RuntimeError("SECRET_KEY missing or too short; run `python manage.py init` to create .env")
TOKEN_TTL = timedelta(hours=12)
PATIENT_TOKEN_TTL = timedelta(days=30)

Db = Annotated[Session, Depends(get_db)]


def iso(d: datetime | None) -> str | None:
    # SQLite drops tzinfo; everything is stored as UTC.
    return None if d is None else (d if d.tzinfo else d.replace(tzinfo=timezone.utc)).isoformat()


def hash_pw(p: str) -> str:
    return bcrypt.hashpw(p.encode(), bcrypt.gensalt()).decode()


DUMMY_HASH = hash_pw(secrets.token_hex(8))


def check_pw(p: str, h: str | None) -> bool:
    """Always runs bcrypt (against a dummy hash when there is none) so timing doesn't reveal which accounts exist."""
    b = p.encode()
    return len(b) <= 72 and bcrypt.checkpw(b, (h or DUMMY_HASH).encode()) and h is not None


def sha256(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def sign(msg: str) -> str:
    return hmac.new(SECRET_KEY.encode(), msg.encode(), hashlib.sha256).hexdigest()[:32]


def make_token(sub: int, typ: str) -> str:
    ttl = PATIENT_TOKEN_TTL if typ == "patient" else TOKEN_TTL
    return jwt.encode({"sub": str(sub), "typ": typ, "exp": now() + ttl}, SECRET_KEY, algorithm="HS256")


bearer = HTTPBearer(auto_error=False)
Cred = Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)]


def _subject(cred: HTTPAuthorizationCredentials | None, typ: str) -> int | None:
    """Token subject id if the token is valid and of the given type (staff tokens can't act as patients and vice versa)."""
    try:
        claims = jwt.decode(cred.credentials, SECRET_KEY, algorithms=["HS256"]) if cred else {}
    except jwt.PyJWTError:
        return None
    return int(claims["sub"]) if claims.get("typ", "staff") == typ and "sub" in claims else None


def current_staff(db: Db, cred: Cred) -> Staff:
    sub = _subject(cred, "staff")
    staff = db.get(Staff, sub) if sub else None
    if not staff or not staff.active:  # checked per request so disabling an account takes effect immediately
        raise HTTPException(401, "Not authenticated")
    return staff


def require(role: str):
    def dep(staff: Annotated[Staff, Depends(current_staff)]) -> Staff:
        if staff.role != role:
            raise HTTPException(403, "Forbidden")
        return staff
    return dep


Doctor = Annotated[Staff, Depends(require("doctor"))]
Admin = Annotated[Staff, Depends(require("super_admin"))]


def current_patient(db: Db, cred: Cred) -> Patient:
    sub = _subject(cred, "patient")
    p = db.get(Patient, sub) if sub else None
    if not p or not p.password_hash:
        raise HTTPException(401, "Not authenticated")
    return p


PatientDep = Annotated[Patient, Depends(current_patient)]


def current_kiosk(db: Db, x_kiosk_key: Annotated[str, Header()]) -> Kiosk:
    kiosk = db.scalar(select(Kiosk).where(Kiosk.api_key_hash == sha256(x_kiosk_key)))
    if not kiosk:
        raise HTTPException(401, "Unknown kiosk key")
    kiosk.last_seen = now()
    db.commit()
    return kiosk


KioskDep = Annotated[Kiosk, Depends(current_kiosk)]
