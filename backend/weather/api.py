"""Read-only REST API. It only reads the DB and never calls the internet."""

from datetime import UTC, datetime, timedelta

from fastapi import FastAPI, HTTPException, Query
from sqlalchemy import select, text

from weather.db import Location, Observation, Session

# No public /docs or /openapi.json in production: smaller attack surface.
app = FastAPI(title="Weather API", docs_url=None, redoc_url=None, openapi_url=None)

FIELDS = ("observed_at", "temperature_c", "apparent_temperature_c",
          "relative_humidity_pct", "wind_speed_kmh", "weather_code")


def as_dict(obj, fields):
    return {f: getattr(obj, f) for f in fields} if obj else None


def location(loc):
    return as_dict(loc, ("id", "name", "country", "latitude", "longitude"))


@app.get("/healthz")  # liveness: process is up (doesn't check DB, so a DB outage won't restart-loop pods)
def healthz():
    return {"status": "ok"}


@app.get("/readyz")  # readiness: only send traffic here when the DB is reachable
def readyz():
    try:
        with Session() as s:
            s.execute(text("SELECT 1"))
    except Exception:
        raise HTTPException(503, "database unavailable") from None
    return {"status": "ready"}


@app.get("/api/weather/current")
def current():
    with Session() as s:
        latest = s.scalars(
            select(Observation)
            .distinct(Observation.location_id)  # newest row per location
            .order_by(Observation.location_id, Observation.observed_at.desc())
        )
        by_location = {o.location_id: o for o in latest}
        return [
            {"location": location(loc), "current": as_dict(by_location.get(loc.id), FIELDS)}
            for loc in s.scalars(select(Location).order_by(Location.name))
        ]


@app.get("/api/locations/{location_id}/history")
def history(location_id: int, hours: int = Query(24, ge=1, le=720)):  # bounded: max 30 days
    with Session() as s:
        loc = s.get(Location, location_id)
        if loc is None:
            raise HTTPException(404, "location not found")
        rows = s.scalars(
            select(Observation)
            .where(Observation.location_id == location_id,
                   Observation.observed_at >= datetime.now(UTC) - timedelta(hours=hours))
            .order_by(Observation.observed_at)
        )
        return {"location": location(loc), "observations": [as_dict(o, FIELDS) for o in rows]}
