import os
from datetime import date, datetime, timezone

from dotenv import load_dotenv
from sqlalchemy import JSON, CheckConstraint, DateTime, Float, ForeignKey, String, Text, create_engine
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship, sessionmaker

load_dotenv()

DATABASE_URL = os.environ.get("DATABASE_URL", "sqlite:///./scanophy.db")
# pool_pre_ping: Neon closes idle connections when its compute sleeps; test before reuse instead of failing with a 500.
engine = create_engine(
    DATABASE_URL,
    connect_args={"check_same_thread": False} if DATABASE_URL.startswith("sqlite") else {},
    pool_pre_ping=True,
)
SessionLocal = sessionmaker(engine, expire_on_commit=False)

VITALS = ("weight", "height", "spo2", "pulse", "temp", "sys", "dia")
RISKS = ("low", "moderate", "high")
STATUSES = ("waiting", "in_consultation", "done")


def now() -> datetime:
    return datetime.now(timezone.utc)


class Base(DeclarativeBase):
    type_annotation_map = {datetime: DateTime(timezone=True)}


class Staff(Base):
    __tablename__ = "staff"
    __table_args__ = (CheckConstraint("role IN ('doctor', 'super_admin')", name="staff_role"),)
    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(100))
    username: Mapped[str] = mapped_column(String(50), unique=True)
    password_hash: Mapped[str] = mapped_column(String(100))
    role: Mapped[str] = mapped_column(String(20))
    active: Mapped[bool] = mapped_column(default=True)
    created_at: Mapped[datetime] = mapped_column(default=now)


class Kiosk(Base):
    __tablename__ = "kiosks"
    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(100))
    api_key_hash: Mapped[str] = mapped_column(String(64), unique=True)  # sha256 hex of a random 32-byte key
    settings: Mapped[dict] = mapped_column(JSON, default=dict)  # display + calibration, see main.KioskSettings
    doctor_id: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"))  # null = any doctor
    last_seen: Mapped[datetime | None]
    created_at: Mapped[datetime] = mapped_column(default=now)


class Patient(Base):
    # Identity kept apart from vitals/waveforms (SRS 5.3).
    __tablename__ = "patients"
    __table_args__ = (CheckConstraint("gender IN ('male', 'female', 'other')", name="patient_gender"),)
    id: Mapped[int] = mapped_column(primary_key=True)
    phone: Mapped[str] = mapped_column(String(15), unique=True)
    name: Mapped[str] = mapped_column(String(100))
    dob: Mapped[date]
    gender: Mapped[str] = mapped_column(String(10))
    password_hash: Mapped[str | None] = mapped_column(String(100))  # null = walk-in who never registered in the app
    created_at: Mapped[datetime] = mapped_column(default=now)


class ScreeningSession(Base):
    __tablename__ = "sessions"
    __table_args__ = (
        CheckConstraint("risk IN ('low', 'moderate', 'high')", name="session_risk"),
        CheckConstraint(f"status IN {STATUSES}", name="session_status"),
    )
    id: Mapped[int] = mapped_column(primary_key=True)
    client_id: Mapped[str] = mapped_column(String(64), unique=True)  # kiosk-generated UUID, makes sync retries idempotent
    kiosk_id: Mapped[int] = mapped_column(ForeignKey("kiosks.id"), index=True)
    patient_id: Mapped[int | None] = mapped_column(ForeignKey("patients.id"), index=True)
    captured_at: Mapped[datetime] = mapped_column(index=True)
    received_at: Mapped[datetime] = mapped_column(default=now)
    risk: Mapped[str] = mapped_column(String(10))
    recommendations: Mapped[list] = mapped_column(JSON)
    symptoms: Mapped[str | None] = mapped_column(Text)  # patient's own words, in `language`
    language: Mapped[str | None] = mapped_column(String(5))
    symptoms_en: Mapped[str | None] = mapped_column(Text)  # AI English summary for the doctor
    status: Mapped[str | None] = mapped_column(String(20), index=True)  # null for anonymous sessions
    token_no: Mapped[int | None]  # per kiosk per day

    patient: Mapped[Patient | None] = relationship(lazy="joined")
    readings: Mapped[list["VitalReading"]] = relationship(lazy="selectin", cascade="all, delete-orphan")
    ecg: Mapped["EcgRecording | None"] = relationship(lazy="select", cascade="all, delete-orphan")
    consultation: Mapped["Consultation | None"] = relationship(back_populates="session", lazy="select", cascade="all, delete-orphan")


class VitalReading(Base):
    __tablename__ = "vital_readings"
    __table_args__ = (CheckConstraint(f"vital IN {VITALS}", name="reading_vital"),)
    session_id: Mapped[int] = mapped_column(ForeignKey("sessions.id", ondelete="CASCADE"), primary_key=True)
    vital: Mapped[str] = mapped_column(String(10), primary_key=True)
    value: Mapped[float] = mapped_column(Float)
    captured_at: Mapped[datetime]  # FR-7.4


class EcgRecording(Base):
    __tablename__ = "ecg_recordings"
    session_id: Mapped[int] = mapped_column(ForeignKey("sessions.id", ondelete="CASCADE"), primary_key=True)
    sample_rate: Mapped[int]
    samples: Mapped[list] = mapped_column(JSON)


class KioskPairing(Base):
    """QR shown on the kiosk; the patient app claims it once, within a couple of minutes."""
    __tablename__ = "kiosk_pairings"
    code: Mapped[str] = mapped_column(String(64), primary_key=True)
    kiosk_id: Mapped[int] = mapped_column(ForeignKey("kiosks.id", ondelete="CASCADE"), index=True)
    patient_id: Mapped[int | None] = mapped_column(ForeignKey("patients.id", ondelete="CASCADE"))
    expires_at: Mapped[datetime]


class Consultation(Base):
    __tablename__ = "consultations"
    id: Mapped[int] = mapped_column(primary_key=True)
    session_id: Mapped[int] = mapped_column(ForeignKey("sessions.id", ondelete="CASCADE"), unique=True)
    doctor_id: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"))
    qa: Mapped[list] = mapped_column(JSON, default=list)  # [{"q", "options", "a"}]; a=None while pending
    ai_suggestion: Mapped[dict | None] = mapped_column(JSON)
    diagnosis: Mapped[str] = mapped_column(Text, default="")
    notes: Mapped[str] = mapped_column(Text, default="")
    tests: Mapped[list] = mapped_column(JSON, default=list)
    follow_up: Mapped[date | None]
    started_at: Mapped[datetime] = mapped_column(default=now)
    finalized_at: Mapped[datetime | None]

    session: Mapped[ScreeningSession] = relationship(back_populates="consultation", lazy="joined")
    doctor: Mapped[Staff | None] = relationship(lazy="joined")
    items: Mapped[list["PrescriptionItem"]] = relationship(lazy="selectin", cascade="all, delete-orphan")


class Medicine(Base):
    __tablename__ = "medicines"
    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(100), index=True)
    strength: Mapped[str] = mapped_column(String(50), default="")
    form: Mapped[str] = mapped_column(String(30), default="tablet")
    default_dose: Mapped[str] = mapped_column(String(100), default="1-0-1")
    default_days: Mapped[int] = mapped_column(default=5)
    added_by: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"))  # null = seeded


class PrescriptionItem(Base):
    __tablename__ = "prescription_items"
    id: Mapped[int] = mapped_column(primary_key=True)
    consultation_id: Mapped[int] = mapped_column(ForeignKey("consultations.id", ondelete="CASCADE"), index=True)
    medicine_id: Mapped[int] = mapped_column(ForeignKey("medicines.id"))
    dose: Mapped[str] = mapped_column(String(100))
    days: Mapped[int]
    instructions: Mapped[str] = mapped_column(String(200), default="")

    medicine: Mapped[Medicine] = relationship(lazy="joined")


def get_db():
    with SessionLocal() as db:
        yield db


def create_tables() -> None:
    """Tests only; real databases are migrated with `alembic upgrade head`."""
    Base.metadata.create_all(engine)

