import os
import tempfile

os.environ["SECRET_KEY"] = "test-secret-" + "x" * 32
os.environ["DATABASE_URL"] = "sqlite:///" + os.path.join(tempfile.mkdtemp(), "t.db")
os.environ.pop("GEMINI_API_KEY", None)  # tests never call the real AI

from app.auth import hash_pw, sha256  # noqa: E402
from app.db import Kiosk, SessionLocal, Staff, create_tables  # noqa: E402

create_tables()
with SessionLocal() as db:
    db.add(Staff(name="Owner", username="owner", password_hash=hash_pw("ownerpass"), role="super_admin"))
    db.add(Kiosk(name="K1", api_key_hash=sha256("kiosk-key"), settings={}))
    db.commit()
