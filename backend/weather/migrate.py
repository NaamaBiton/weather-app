"""Migration Job: creates tables, adds the locations, and sets up least-privilege DB users.

This is the only component that uses the DB admin password. The app components get
their own users, so a hacked pod can't tamper with the data:
  weather_api        -> can only read
  weather_collector  -> can read and add new rows (cannot change or delete history)
"""

import os

from psycopg import sql
from sqlalchemy.dialects.postgresql import insert

from weather.db import Base, Location, engine

LOCATIONS = [
    ("Tel Aviv", "Israel", 32.0853, 34.7818),
    ("London", "United Kingdom", 51.5072, -0.1276),
    ("New York", "United States", 40.7128, -74.0060),
    ("Tokyo", "Japan", 35.6762, 139.6503),
    ("Sydney", "Australia", -33.8688, 151.2093),
    ("Sao Paulo", "Brazil", -23.5505, -46.6333),
    ("Stockholm", "Sweden", 59.3293, 18.0686),
    ("Cape Town", "South Africa", -33.9249, 18.4241),
]

USERS = {"weather_api": "API_DB_PASSWORD", "weather_collector": "COLLECTOR_DB_PASSWORD"}

GRANTS = [
    "REVOKE CREATE ON SCHEMA public FROM PUBLIC",
    "GRANT USAGE ON SCHEMA public TO weather_api, weather_collector",
    "GRANT SELECT ON locations, observations TO weather_api, weather_collector",
    "GRANT INSERT ON observations TO weather_collector",
    "GRANT USAGE ON SEQUENCE observations_id_seq TO weather_collector",
]


def main():
    Base.metadata.create_all(engine)
    with engine.begin() as conn:
        conn.execute(insert(Location).on_conflict_do_nothing().values(
            [{"name": n, "country": c, "latitude": lat, "longitude": lon}
             for n, c, lat, lon in LOCATIONS]))

        cur = conn.connection.driver_connection.cursor()
        for user, password_env in USERS.items():
            cur.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", (user,))
            action = "ALTER" if cur.fetchone() else "CREATE"
            # sql.Identifier / sql.Literal quote safely (DDL can't use normal query parameters)
            cur.execute(sql.SQL(action + " ROLE {} LOGIN PASSWORD {}").format(
                sql.Identifier(user), sql.Literal(os.environ[password_env])))
        for grant in GRANTS:
            cur.execute(grant)
    print("migration complete")


if __name__ == "__main__":
    main()
