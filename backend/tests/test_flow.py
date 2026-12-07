"""Patient app, QR pairing, doctor queue and AI consultation (AI stubbed)."""
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

from app import ai
from app.db import KioskPairing, Medicine, SessionLocal
from app.main import app

c = TestClient(app)
KIOSK = {"X-Kiosk-Key": "kiosk-key"}
NOW = datetime.now(timezone.utc).isoformat()
PATIENT = {"phone": "9123456780", "name": "Asha Rao", "dob": "1985-03-10", "gender": "female", "password": "secret12"}


def bearer(tok):
    return {"Authorization": f"Bearer {tok}"}


def staff(username, password):
    return bearer(c.post("/auth/login", json={"username": username, "password": password}).json()["token"])


@pytest.fixture(scope="module")
def doctor():
    admin = staff("owner", "ownerpass")
    r = c.post("/admin/staff", headers=admin, json={"name": "Dr Flow", "username": "drflow", "password": "doctorpass", "role": "doctor"})
    assert r.status_code == 201
    with SessionLocal() as db:
        db.add(Medicine(name="Paracetamol", strength="500 mg", form="tablet", default_dose="1-1-1", default_days=3))
        db.commit()
    return staff("drflow", "doctorpass")


def test_patient_register_login_and_token_isolation(doctor):
    r = c.post("/patient/register", json=PATIENT)
    assert r.status_code == 201, r.text
    p = r.json()
    assert p["patient"]["name"] == "Asha Rao" and p["patient"]["age"] >= 40
    assert c.post("/patient/register", json=PATIENT).status_code == 409
    assert c.post("/patient/login", json={"phone": PATIENT["phone"], "password": "wrong"}).status_code == 401
    tok = c.post("/patient/login", json={"phone": PATIENT["phone"], "password": "secret12"}).json()["token"]
    assert c.get("/patient/me", headers=bearer(tok)).json()["phone"] == PATIENT["phone"]
    # a patient token never works as staff (patient id 1 vs staff id 1), and staff tokens never work as patient
    assert c.get("/me", headers=bearer(tok)).status_code == 401
    assert c.get("/doctor/queue", headers=bearer(tok)).status_code == 401
    assert c.get("/patient/me", headers=doctor).status_code == 401


def test_walk_in_then_register_claims_history():
    r = c.post("/kiosk/patients", headers=KIOSK, json={"phone": "9000000001", "name": "Walk In", "dob": "1970-01-01", "gender": "male"})
    assert r.json()["existing"] is False and r.json()["patient"]["has_app"] is False
    again = c.post("/kiosk/patients", headers=KIOSK, json={"phone": "9000000001", "name": "Other", "dob": "1999-01-01", "gender": "female"})
    assert again.json()["existing"] is True and again.json()["patient"]["name"] == "Walk In"  # kiosk can't rename
    pid = r.json()["patient"]["id"]
    c.post("/kiosk/sessions", headers=KIOSK, json={"client_id": "walkin-0001", "captured_at": NOW, "patient_id": pid, "readings": []})
    tok = c.post("/patient/register", json={**PATIENT, "phone": "9000000001"}).json()["token"]
    assert len(c.get("/patient/visits", headers=bearer(tok)).json()) == 1


def test_pairing_is_single_use_and_expires():
    tok = c.post("/patient/login", json={"phone": PATIENT["phone"], "password": "secret12"}).json()["token"]
    pr = c.post("/kiosk/pairings", headers=KIOSK).json()
    assert pr["qr"] == f"scanophy:pair:{pr['code']}"
    st = c.get(f"/kiosk/pairings/{pr['code']}", headers=KIOSK).json()
    assert st == {"patient": None, "expired": False}
    assert c.post("/patient/pair", headers=bearer(tok), json={"code": pr["code"]}).status_code == 200
    assert c.get(f"/kiosk/pairings/{pr['code']}", headers=KIOSK).json()["patient"]["name"] == "Asha Rao"
    assert c.post("/patient/pair", headers=bearer(tok), json={"code": pr["code"]}).status_code == 404  # used
    old = c.post("/kiosk/pairings", headers=KIOSK).json()["code"]
    with SessionLocal() as db:
        db.get(KioskPairing, old).expires_at = datetime.now(timezone.utc) - timedelta(seconds=1)
        db.commit()
    assert c.post("/patient/pair", headers=bearer(tok), json={"code": old}).status_code == 404
    assert c.get(f"/kiosk/pairings/{old}", headers=KIOSK).json()["expired"] is True


def test_queue_consultation_and_prescription(doctor, monkeypatch):
    me = c.post("/patient/login", json={"phone": PATIENT["phone"], "password": "secret12"}).json()
    body = {"client_id": "flow-0001", "captured_at": NOW, "patient_id": me["patient"]["id"], "language": "hi",
            "symptoms": "बुखार और सिर दर्द", "readings": [{"vital": "temp", "value": 38.4, "captured_at": NOW}]}
    monkeypatch.setattr(ai, "summarise", lambda text, lang: "Fever and headache.")
    s1 = c.post("/kiosk/sessions", headers=KIOSK, json=body).json()
    s2 = c.post("/kiosk/sessions", headers=KIOSK, json={**body, "client_id": "flow-0002"}).json()
    assert s1["status"] == "waiting" and s2["token_no"] == s1["token_no"] + 1
    assert s1["symptoms_en"] is None  # filled by the background task after the response

    q = c.get("/doctor/queue", headers=doctor).json()
    mine = next(x for x in q if x["id"] == s1["id"])
    assert mine["patient"]["name"] == "Asha Rao" and mine["symptoms_en"] == "Fever and headache."

    con = c.post(f"/doctor/sessions/{s1['id']}/consultation", headers=doctor).json()
    assert con["session"]["status"] == "in_consultation" and con["qa"] == []
    cid = con["id"]

    asked = []

    def fake_next(ctx, qa, max_q):
        assert "38.4" in ctx and "Fever and headache." in ctx
        asked.append([x["a"] for x in qa])
        return {"done": len(qa) >= 2, "question": f"Q{len(qa) + 1}?", "options": ["Yes", "No"]}

    monkeypatch.setattr(ai, "next_question", fake_next)
    r = c.post(f"/doctor/consultations/{cid}/next", headers=doctor, json={}).json()
    assert r["question"] == "Q1?" and r["options"] == ["Yes", "No"]
    # asking again without an answer returns the same pending question (no extra AI call)
    assert c.post(f"/doctor/consultations/{cid}/next", headers=doctor, json={}).json()["question"] == "Q1?"
    r = c.post(f"/doctor/consultations/{cid}/next", headers=doctor, json={"answer": "Yes"}).json()
    assert r["question"] == "Q2?"
    r = c.post(f"/doctor/consultations/{cid}/next", headers=doctor, json={"answer": "Since 3 days"}).json()
    assert r["done"] is True and [x["a"] for x in r["qa"]] == ["Yes", "Since 3 days"]
    assert len(asked) == 3

    para = c.get("/medicines", headers=doctor, params={"q": "parac"}).json()[0]
    monkeypatch.setattr(ai, "suggest", lambda ctx, qa, cat: {
        "conditions": [{"name": "Viral fever", "likelihood": "high", "reason": "fever + headache"}],
        "medicines": [{"medicine_id": para["id"], "dose": "1-1-1", "days": 3, "instructions": "after food"},
                      {"medicine_id": 999999, "dose": "1-0-0", "days": 1}],  # not in catalogue -> dropped
        "tests": ["CBC"], "red_flags": []})
    sug = c.post(f"/doctor/consultations/{cid}/suggest", headers=doctor).json()
    assert [m["medicine"]["name"] for m in sug["medicines"]] == ["Paracetamol"]

    rx = {"diagnosis": "", "items": [{"medicine_id": para["id"], "dose": "1-1-1", "days": 3},
                                     {"new_medicine": {"name": "Dolo Cold", "strength": "650 mg"}, "dose": "1-0-1", "days": 2}],
          "tests": ["CBC"], "follow_up": "2030-01-01", "finalize": True}
    assert c.put(f"/doctor/consultations/{cid}", headers=doctor, json=rx).status_code == 422  # no diagnosis
    done = c.put(f"/doctor/consultations/{cid}", headers=doctor, json={**rx, "diagnosis": "Viral fever"}).json()
    assert done["finalized_at"] and done["session"]["status"] == "done" and len(done["items"]) == 2
    assert c.get("/medicines", headers=doctor, params={"q": "dolo"}).json()[0]["strength"] == "650 mg"  # added
    assert c.put(f"/doctor/consultations/{cid}", headers=doctor, json=rx).status_code == 409  # locked
    assert all(x["id"] != s1["id"] for x in c.get("/doctor/queue", headers=doctor).json())

    visits = c.get("/patient/visits", headers=bearer(me["token"])).json()
    v = next(x for x in visits if x["id"] == s1["id"])
    assert v["consultation"]["diagnosis"] == "Viral fever"
    other = next(x for x in visits if x["id"] == s2["id"])
    assert other["consultation"] is None


def test_ai_failure_is_503_and_queue_scoped_to_kiosk_doctor(doctor, monkeypatch):
    sid = c.get("/doctor/queue", headers=doctor).json()[0]["id"]
    cid = c.post(f"/doctor/sessions/{sid}/consultation", headers=doctor).json()["id"]
    # no GEMINI_API_KEY in tests -> real ai module raises AIError
    r = c.post(f"/doctor/consultations/{cid}/next", headers=doctor, json={})
    assert r.status_code == 503 and "GEMINI_API_KEY" in r.json()["detail"]

    admin = staff("owner", "ownerpass")
    other = c.post("/admin/staff", headers=admin, json={"name": "Dr B", "username": "drb", "password": "doctorpass", "role": "doctor"}).json()
    kiosk_id = c.get("/admin/kiosks", headers=admin).json()[0]["id"]
    assert c.put(f"/admin/kiosks/{kiosk_id}/doctor", headers=admin, json={"doctor_id": other["id"]}).json()["doctor_id"] == other["id"]
    assert c.get("/doctor/queue", headers=doctor).json() == []
    assert c.get("/doctor/queue", headers=staff("drb", "doctorpass")).json() != []
    assert c.put(f"/admin/kiosks/{kiosk_id}/doctor", headers=admin, json={"doctor_id": None}).status_code == 200
