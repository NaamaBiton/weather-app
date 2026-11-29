# One image, three entrypoints (api / collector / migrate) -> one thing to build, scan and sign.
# Base image pinned by digest: a tag can be re-pointed, a digest cannot. Dependabot bumps it.

FROM python:3.14-slim@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604 AS build
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
COPY requirements.txt /tmp/requirements.txt
# --require-hashes: every wheel must match the hash in the lockfile (tamper protection).
RUN python -m venv /venv \
 && /venv/bin/pip install --require-hashes --no-deps -r /tmp/requirements.txt \
 && /venv/bin/pip uninstall -y pip

FROM python:3.14-slim@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604
ENV PATH=/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1
RUN useradd --uid 10001 --user-group --no-create-home --shell /usr/sbin/nologin app
COPY --from=build /venv /venv
WORKDIR /app
# Code owned by root, run as 10001 -> the process cannot modify its own code.
COPY weather/ ./weather/
USER 10001:10001
EXPOSE 8000
CMD ["uvicorn", "weather.api:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log", "--no-server-header"]
