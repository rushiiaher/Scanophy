from datetime import datetime, timezone

from fastapi.testclient import TestClient

from app.main import app
from app.scoring import score

c = TestClient(app)
NOW = datetime.now(timezone.utc).isoformat()
KIOSK = {"X-Kiosk-Key": "kiosk-key"}


def auth(u, p):
    r = c.post("/auth/login", json={"username": u, "password": p})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


def walk_in(phone, name="Test Patient"):
    r = c.post("/kiosk/patients", headers=KIOSK, json={"phone": phone, "name": name, "dob": "1990-01-01", "gender": "male"})
    assert r.status_code == 200, r.text
    return r.json()["patient"]["id"]


def session(client_id, patient_id=None, **vitals):
    readings = [{"vital": k, "value": v, "captured_at": NOW} for k, v in vitals.items()]
    return c.post("/kiosk/sessions", headers=KIOSK, json={"client_id": client_id, "captured_at": NOW, "patient_id": patient_id,
                                                          "readings": readings, "ecg": {"sample_rate": 250, "samples": [0.1, 0.5, 0.2]}})


def test_scoring():
    normal = {"weight": 65, "height": 170, "spo2": 98, "pulse": 72, "temp": 36.7, "sys": 118, "dia": 76}
    assert score(normal)[0] == "low"
    assert score({**normal, "spo2": 90})[0] == "moderate"
    assert score({**normal, "spo2": 90, "temp": 38.2, "sys": 150})[0] == "high"
    assert score({})[0] == "low"


def test_full_flow():
    admin = auth("owner", "ownerpass")
    assert c.post("/auth/login", json={"username": "owner", "password": "nope"}).status_code == 401
    assert c.get("/admin/overview").status_code == 401
    assert c.post("/kiosk/sessions", headers={"X-Kiosk-Key": "bad"}, json={}).status_code == 401

    # owner creates a doctor; duplicate username rejected
    r = c.post("/admin/staff", headers=admin, json={"name": "Dr A", "username": "dra", "password": "doctorpass", "role": "doctor"})
    assert r.status_code == 201
    doc_id = r.json()["id"]
    assert c.post("/admin/staff", headers=admin, json={"name": "x", "username": "dra", "password": "doctorpass", "role": "doctor"}).status_code == 409
    doc = auth("dra", "doctorpass")
    assert c.get("/admin/overview", headers=doc).status_code == 403
    assert c.get("/doctor/sessions", headers=admin).status_code == 403

    # kiosk upload is idempotent on client_id (offline sync retries)
    pid = walk_in("9876543210")
    r1 = session("client-0001", pid, spo2=90, pulse=110, temp=38.0)
    assert r1.status_code == 201 and r1.json()["risk"] == "high"
    r2 = session("client-0001", pid, spo2=90, pulse=110, temp=38.0)
    assert r2.json()["id"] == r1.json()["id"]
    anon = session("client-0002", None, spo2=98).json()
    assert anon["status"] is None and anon["token_no"] is None
    session("client-0003", pid, spo2=97)
    assert session("client-0004", 99999, spo2=97).status_code == 422  # unknown patient

    # doctor sees only identified sessions, with history
    lst = c.get("/doctor/sessions", headers=doc).json()
    assert lst["total"] == 2 and all(s["patient"]["phone"] == "9876543210" for s in lst["items"])
    assert c.get(f"/doctor/sessions/{anon['id']}", headers=doc).status_code == 404
    d = c.get(f"/doctor/sessions/{r1.json()['id']}", headers=doc).json()
    assert len(d["history"]) == 2 and d["ecg"] == [0.1, 0.5, 0.2]
    assert c.get("/doctor/sessions", headers=doc, params={"q": "98765", "risk": "high"}).json()["total"] == 1

    # signed report link works; tampered one does not
    tok = r1.json()["report_token"]
    assert c.get(f"/reports/{tok}").status_code == 200
    assert c.get(f"/reports/{tok[:-1]}0").status_code == 404
    assert c.get("/reports/garbage").status_code == 404

    # overview masks phone numbers
    ov = c.get("/admin/overview", headers=admin).json()
    assert ov["sessions"] == 3 and ov["identified"] == 2
    assert all(s["patient"]["phone"] is None or s["patient"]["phone"].startswith("••") for s in ov["recent"])

    # kiosk settings: validated, visible to kiosk
    k = ov["kiosks"][0]
    bad = {**k["settings"], "weight_factor": 9}
    assert c.put(f"/admin/kiosks/{k['id']}/settings", headers=admin, json=bad).status_code == 422
    good = {**k["settings"], "ecg_seconds": 20, "kiosk_name": "Lobby"}
    assert c.put(f"/admin/kiosks/{k['id']}/settings", headers=admin, json=good).status_code == 200
    assert c.get("/kiosk/me", headers=KIOSK).json()["settings"]["ecg_seconds"] == 20
    new = c.post("/admin/kiosks", headers=admin, json={"name": "K2"}).json()
    assert c.get("/kiosk/me", headers={"X-Kiosk-Key": new["api_key"]}).json()["name"] == "K2"

    # owner can't lock themselves out; disabling a doctor revokes access immediately
    me = c.get("/me", headers=admin).json()
    assert c.patch(f"/admin/staff/{me['id']}", headers=admin, json={"active": False}).status_code == 400
    assert c.patch(f"/admin/staff/{me['id']}", headers=admin, json={"role": "doctor"}).status_code == 400
    assert c.delete(f"/admin/staff/{me['id']}", headers=admin).status_code == 400
    assert c.patch(f"/admin/staff/{doc_id}", headers=admin, json={"active": False}).status_code == 200
    assert c.get("/doctor/sessions", headers=doc).status_code == 401
    assert c.delete(f"/admin/staff/{doc_id}", headers=admin).status_code == 204
