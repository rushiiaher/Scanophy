"""Doctor queue, AI-assisted consultation, prescriptions and the medicine catalogue."""
from datetime import date

from fastapi import APIRouter, HTTPException, Query
from pydantic import BaseModel, Field, model_validator
from sqlalchemy import or_, select
from sqlalchemy.orm import Session

from . import ai
from .auth import Admin, Db, Doctor
from .db import Consultation, Kiosk, Medicine, PrescriptionItem, ScreeningSession, SessionLocal, Staff, now
from .serialize import age, consultation_out, medicine_out, patient_out, session_out

router = APIRouter()
MAX_QUESTIONS = 10
UNITS = {"weight": "kg", "height": "cm", "spo2": "%", "pulse": "bpm", "temp": "°C", "sys": "mmHg", "dia": "mmHg"}


def summarise_session(session_id: int) -> None:
    """Background task after upload; on failure the doctor just sees the original words (retried on consult start)."""
    with SessionLocal() as db:
        s = db.get(ScreeningSession, session_id)
        if s and s.symptoms and not s.symptoms_en:
            _summarise(s, db)


def _summarise(s: ScreeningSession, db: Session) -> None:
    try:
        s.symptoms_en = ai.summarise(s.symptoms, s.language)
        db.commit()
    except ai.AIError:
        db.rollback()


def _context(s: ScreeningSession) -> str:
    p = s.patient
    vitals = ", ".join(f"{r.vital} {r.value:g} {UNITS[r.vital]}" for r in s.readings) or "none measured"
    return (
        f"Patient: {age(p.dob)} year old {p.gender}.\n"
        f"Kiosk vitals: {vitals}. ECG: {'recorded' if s.ecg else 'not recorded'}. Rule-based screening risk: {s.risk}.\n"
        f"Presenting complaint: {s.symptoms_en or s.symptoms or 'not given'}"
    )


def _ai(fn, *args):
    try:
        return fn(*args)
    except ai.AIError as e:
        raise HTTPException(503, str(e))


# ---------- queue ----------

@router.get("/doctor/queue")
def queue(me: Doctor, db: Db):
    """Waiting / in-consultation patients from kiosks assigned to this doctor (or to no one)."""
    rows = db.scalars(
        select(ScreeningSession).join(Kiosk).where(
            ScreeningSession.status.in_(("waiting", "in_consultation")),
            or_(Kiosk.doctor_id == me.id, Kiosk.doctor_id.is_(None)),
        ).order_by(ScreeningSession.captured_at)
    )
    return [session_out(s, patient=patient_out(s.patient)) for s in rows]


def _session(session_id: int, db: Session) -> ScreeningSession:
    s = db.get(ScreeningSession, session_id)
    if not s or not s.patient:
        raise HTTPException(404, "Session not found")
    return s


def _consultation(cid: int, db: Session, open_only: bool = False) -> Consultation:
    c = db.get(Consultation, cid)
    if not c:
        raise HTTPException(404, "Consultation not found")
    if open_only and c.finalized_at:
        raise HTTPException(409, "Consultation already finalised")
    return c


def _full(c: Consultation) -> dict:
    s = c.session
    return {**consultation_out(c), "session": session_out(s, ecg=True, patient=patient_out(s.patient))}


@router.post("/doctor/sessions/{session_id}/consultation")
def start(session_id: int, me: Doctor, db: Db):
    """Start (or resume) the consultation for a queued session."""
    s = _session(session_id, db)
    if s.consultation is None:
        s.consultation = Consultation(doctor_id=me.id)
        s.status = "in_consultation"
        db.commit()
    if s.symptoms and not s.symptoms_en:
        _summarise(s, db)
    return _full(s.consultation)


@router.get("/doctor/consultations/{cid}")
def get_consultation(cid: int, _: Doctor, db: Db):
    return _full(_consultation(cid, db))


class AnswerIn(BaseModel):
    answer: str | None = Field(None, max_length=500)


@router.post("/doctor/consultations/{cid}/next")
def next_question(cid: int, body: AnswerIn, _: Doctor, db: Db):
    """Records the answer to the pending question (if any) and returns the next AI question, or done."""
    c = _consultation(cid, db, open_only=True)
    qa = [dict(x) for x in c.qa]
    pending = qa[-1] if qa and qa[-1].get("a") is None else None
    if pending and not (body.answer and body.answer.strip()):
        return {"done": False, "question": pending["q"], "options": pending["options"], "qa": qa}
    if pending:
        pending["a"] = body.answer.strip()
    answered = sum(1 for x in qa if x.get("a") is not None)
    res = {"done": True, "question": "", "options": []}
    if answered < MAX_QUESTIONS:
        c.qa = list(qa)  # keep the answer even if the AI call fails (copy: JSON columns only see new objects)
        db.commit()
        res = _ai(ai.next_question, _context(c.session), qa, MAX_QUESTIONS)
        if not res["done"]:
            qa.append({"q": res["question"], "options": res["options"], "a": None})
    c.qa = list(qa)
    db.commit()
    return {**res, "qa": qa}


@router.post("/doctor/consultations/{cid}/suggest")
def suggest(cid: int, _: Doctor, db: Db):
    c = _consultation(cid, db, open_only=True)
    catalogue = [medicine_out(m) for m in db.scalars(select(Medicine).order_by(Medicine.name))]
    res = _ai(ai.suggest, _context(c.session), [x for x in c.qa if x.get("a") is not None], catalogue)
    by_id = {m["id"]: m for m in catalogue}
    # The AI may only pick catalogue medicines; anything else is dropped.
    res["medicines"] = [
        {"medicine": by_id[m["medicine_id"]], "dose": str(m.get("dose") or by_id[m["medicine_id"]]["default_dose"])[:100],
         "days": int(m.get("days") or by_id[m["medicine_id"]]["default_days"]), "instructions": str(m.get("instructions") or "")[:200]}
        for m in res.get("medicines") or [] if m.get("medicine_id") in by_id
    ]
    c.ai_suggestion = res
    db.commit()
    return res


# ---------- save / finalise ----------

class MedicineIn(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    strength: str = Field("", max_length=50)
    form: str = Field("tablet", max_length=30)
    default_dose: str = Field("1-0-1", max_length=100)
    default_days: int = Field(5, ge=1, le=365)


class ItemIn(BaseModel):
    medicine_id: int | None = None
    new_medicine: MedicineIn | None = None  # typed by the doctor; added to the catalogue
    dose: str = Field(min_length=1, max_length=100)
    days: int = Field(ge=1, le=365)
    instructions: str = Field("", max_length=200)

    @model_validator(mode="after")
    def one_source(self):
        if (self.medicine_id is None) == (self.new_medicine is None):
            raise ValueError("give either medicine_id or new_medicine")
        return self


class ConsultationIn(BaseModel):
    diagnosis: str = Field("", max_length=2000)
    notes: str = Field("", max_length=4000)
    tests: list[str] = Field([], max_length=20)
    follow_up: date | None = None
    items: list[ItemIn] = Field([], max_length=30)
    finalize: bool = False


def _find_or_add(m: MedicineIn, me: Staff, db: Session) -> Medicine:
    existing = db.scalar(select(Medicine).where(Medicine.name.ilike(m.name.strip()), Medicine.strength == m.strength.strip()))
    if existing:
        return existing
    med = Medicine(name=m.name.strip(), strength=m.strength.strip(), form=m.form.strip() or "tablet",
                   default_dose=m.default_dose, default_days=m.default_days, added_by=me.id)
    db.add(med)
    db.flush()
    return med


@router.put("/doctor/consultations/{cid}")
def save(cid: int, body: ConsultationIn, me: Doctor, db: Db):
    c = _consultation(cid, db, open_only=True)
    if body.finalize and not body.diagnosis.strip():
        raise HTTPException(422, "Enter a diagnosis before finalising")
    items = []
    for it in body.items:
        med = db.get(Medicine, it.medicine_id) if it.medicine_id else _find_or_add(it.new_medicine, me, db)
        if not med:
            raise HTTPException(422, f"Unknown medicine {it.medicine_id}")
        items.append(PrescriptionItem(medicine=med, dose=it.dose.strip(), days=it.days, instructions=it.instructions.strip()))
    c.diagnosis, c.notes, c.follow_up = body.diagnosis.strip(), body.notes.strip(), body.follow_up
    c.tests = [t.strip()[:200] for t in body.tests if t.strip()]
    c.items = items
    c.doctor_id = me.id
    if body.finalize:
        c.finalized_at = now()
        c.session.status = "done"
    db.commit()
    return _full(c)


# ---------- medicine catalogue ----------

@router.get("/medicines")
def medicines(_: Doctor, db: Db, q: str = Query("", max_length=100)):
    q = q.strip()
    stmt = select(Medicine).limit(25)
    if q:  # names starting with the query first ("para" -> Paracetamol before Ibuprofen + Paracetamol)
        stmt = stmt.where(Medicine.name.ilike(f"%{q}%")).order_by(Medicine.name.ilike(f"{q}%").desc(), Medicine.name)
    else:
        stmt = stmt.order_by(Medicine.name)
    return [medicine_out(m) for m in db.scalars(stmt)]


@router.get("/admin/medicines")
def all_medicines(_: Admin, db: Db):
    return [{**medicine_out(m), "seeded": m.added_by is None} for m in db.scalars(select(Medicine).order_by(Medicine.name))]


@router.post("/admin/medicines", status_code=201)
def add_medicine(body: MedicineIn, me: Admin, db: Db):
    m = _find_or_add(body, me, db)
    db.commit()
    return medicine_out(m)
