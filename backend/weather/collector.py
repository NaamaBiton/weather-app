"""Collector (Kubernetes CronJob): saves the current weather for every location.

It is the only component allowed to reach the internet (Open-Meteo, no API key).
On the first run it also backfills 30 days of hourly history so charts aren't empty.
Exits with code 1 on failure so Kubernetes retries and the failure is visible.
"""

import logging
import sys
import time
from datetime import UTC, datetime

import httpx
from sqlalchemy import func, select
from sqlalchemy.dialects.postgresql import insert

from weather.db import Location, Observation, Session

URL = "https://api.open-meteo.com/v1/forecast"
VARS = ["temperature_2m", "apparent_temperature", "relative_humidity_2m",
        "wind_speed_10m", "weather_code"]
BACKFILL_DAYS = 30
log = logging.getLogger("collector")


def fetch(locations, **params):
    """One request for all locations; returns one result per location.

    Open-Meteo is an external service: timeouts and 5xx errors are retried with backoff
    (5s, 10s). 4xx errors mean our request is wrong, so they fail immediately.
    """
    query = {
        "latitude": ",".join(str(loc.latitude) for loc in locations),
        "longitude": ",".join(str(loc.longitude) for loc in locations),
        "timezone": "GMT", **params,
    }
    for attempt in range(3):
        try:
            r = httpx.get(URL, timeout=30, params=query)
            r.raise_for_status()
            break
        except (httpx.TransportError, httpx.HTTPStatusError) as e:
            client_error = isinstance(e, httpx.HTTPStatusError) and e.response.status_code < 500
            if client_error or attempt == 2:
                raise
            log.warning("Open-Meteo request failed (%s), retrying", type(e).__name__)
            time.sleep(5 * 2**attempt)
    data = r.json()
    return data if isinstance(data, list) else [data]


def row(location_id, time, temp, feels, humidity, wind, code):
    # External data is untrusted: convert every value to the expected type (fails loudly if not).
    return {
        "location_id": location_id,
        "observed_at": datetime.fromisoformat(time).replace(tzinfo=UTC),
        "temperature_c": float(temp),
        "apparent_temperature_c": float(feels),
        "relative_humidity_pct": int(humidity),
        "wind_speed_kmh": float(wind),
        "weather_code": int(code),
    }


def save(session, rows):
    """Append-only insert; rows that already exist are skipped. Returns how many were new."""
    saved = 0
    for i in range(0, len(rows), 1000):  # chunks stay under DB parameter limits
        stmt = insert(Observation).values(rows[i:i + 1000]).on_conflict_do_nothing()
        saved += len(session.execute(stmt.returning(Observation.id)).all())
    return saved


def main():
    with Session() as s:
        locations = s.scalars(select(Location).order_by(Location.id)).all()

        results = fetch(locations, current=",".join(VARS))
        saved = save(s, [row(loc.id, r["current"]["time"], *(r["current"][v] for v in VARS))
                         for loc, r in zip(locations, results, strict=True)])

        # Backfill locations that have almost no history yet (first deploy / new city)
        counts = dict(s.execute(
            select(Observation.location_id, func.count()).group_by(Observation.location_id)).all())
        missing = [loc for loc in locations if counts.get(loc.id, 0) < 24]
        if missing:
            now = datetime.now(UTC)
            results = fetch(missing, hourly=",".join(VARS),
                            past_days=BACKFILL_DAYS, forecast_days=1)
            rows = [row(loc.id, *values)
                    for loc, r in zip(missing, results, strict=True)
                    for values in zip(r["hourly"]["time"], *(r["hourly"][v] for v in VARS), strict=True)
                    if None not in values]
            saved += save(s, [x for x in rows if x["observed_at"] <= now])  # no forecasts

        s.commit()
    log.info("saved %d new observations", saved)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    try:
        main()
    except Exception:
        log.exception("collection failed")
        sys.exit(1)
