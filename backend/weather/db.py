"""Database connection (settings from env vars) and the two tables."""

import os
from datetime import datetime

from sqlalchemy import DateTime, ForeignKey, String, UniqueConstraint, create_engine
from sqlalchemy.engine import URL
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, sessionmaker

engine = create_engine(
    URL.create(
        "postgresql+psycopg",
        username=os.environ["DB_USER"],
        password=os.environ["DB_PASSWORD"],  # injected from a K8s Secret, never in code
        host=os.environ.get("DB_HOST", "localhost"),
        database=os.environ.get("DB_NAME", "weather"),
        # TLS to the DB is required unless explicitly disabled (local docker-compose only)
        query={"sslmode": os.environ.get("DB_SSLMODE", "require")},
    ),
    pool_pre_ping=True,  # survive DB restarts / failover
)
Session = sessionmaker(engine)


class Base(DeclarativeBase):
    pass


class Location(Base):
    __tablename__ = "locations"
    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(100), unique=True)
    country: Mapped[str] = mapped_column(String(100))
    latitude: Mapped[float]
    longitude: Mapped[float]


class Observation(Base):
    __tablename__ = "observations"
    # One reading per location per timestamp -> re-running the collector never duplicates history
    __table_args__ = (UniqueConstraint("location_id", "observed_at"),)
    id: Mapped[int] = mapped_column(primary_key=True)
    location_id: Mapped[int] = mapped_column(ForeignKey("locations.id"), index=True)
    observed_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    temperature_c: Mapped[float]
    apparent_temperature_c: Mapped[float]
    relative_humidity_pct: Mapped[int]
    wind_speed_kmh: Mapped[float]
    weather_code: Mapped[int]
