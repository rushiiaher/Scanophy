from datetime import date

from .auth import iso
from .db import Consultation, Patient, ScreeningSession


def age(dob: date, today: date | None = None) -> int:
    t = today or date.today()
    return t.year - dob.year - ((t.month, t.day) < (dob.month, dob.day))


def patient_out(p: Patient | None) -> dict | None:
    if p is None:
        return None
    return {"id": p.id, "name": p.name, "phone": p.phone, "gender": p.gender, "dob": p.dob.isoformat(),
            "age": age(p.dob), "has_app": p.password_hash is not None}


def session_out(s: ScreeningSession, *, ecg: bool = False, patient: dict | None = None) -> dict:
    d = {
        "id": s.id,
        "captured_at": iso(s.captured_at),
        "patient": patient,
        "risk": s.risk,
        "recommendations": s.recommendations,
        "readings": {r.vital: r.value for r in s.readings},
        "symptoms": s.symptoms,
        "language": s.language,
        "symptoms_en": s.symptoms_en,
        "status": s.status,
        "token_no": s.token_no,
    }
    if ecg:
        d["ecg"] = s.ecg.samples if s.ecg else []
        d["ecg_sample_rate"] = s.ecg.sample_rate if s.ecg else None
    return d


def medicine_out(m) -> dict:
    return {"id": m.id, "name": m.name, "strength": m.strength, "form": m.form,
            "default_dose": m.default_dose, "default_days": m.default_days}


def consultation_out(c: Consultation) -> dict:
    return {
        "id": c.id,
        "session_id": c.session_id,
        "doctor": c.doctor.name if c.doctor else None,
        "qa": c.qa,
        "ai_suggestion": c.ai_suggestion,
        "diagnosis": c.diagnosis,
        "notes": c.notes,
        "tests": c.tests,
        "follow_up": c.follow_up.isoformat() if c.follow_up else None,
        "started_at": iso(c.started_at),
        "finalized_at": iso(c.finalized_at),
        "items": [{"medicine": medicine_out(i.medicine), "dose": i.dose, "days": i.days, "instructions": i.instructions}
                  for i in c.items],
    }
