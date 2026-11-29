#!/bin/bash
# Deploy runbook. Runs as root on the k3s node through the SSM document "weather-deploy".
# Rendered by Terraform (templatefile); the manifests from k8s/ are embedded below.
#
# Its ONLY input is ImageTag: a full git SHA (SSM rejects anything that isn't 40 hex chars).
# So CI can choose which signed image runs - it can't change manifests or run other commands.
set -euo pipefail
umask 077

export AWS_REGION="${region}" AWS_DEFAULT_REGION="${region}"
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
TAG="{{ ImageTag }}"
REGISTRY="${registry}"
COSIGN_KEY="awskms:///${cosign_key_alias}"
WORK=$(mktemp -d /run/weather-deploy.XXXXXX) # /run is in memory: secrets never touch the disk
trap 'rm -rf "$WORK"' EXIT
# SSM runs without HOME; give tools one, and keep the registry login token in the in-memory
# work dir (deleted on exit) instead of /root/.docker/config.json.
export HOME=/root DOCKER_CONFIG="$WORK/docker"

echo "=== 1. cosign (pinned version, checksum-verified)"
if ! /usr/local/bin/cosign version 2>/dev/null | grep -q "${cosign_version}"; then
  curl -fsSL --retry 3 -o "$WORK/cosign" \
    "https://github.com/sigstore/cosign/releases/download/${cosign_version}/cosign-linux-amd64"
  echo "${cosign_sha256}  $WORK/cosign" | sha256sum -c -
  install -m 0755 "$WORK/cosign" /usr/local/bin/cosign
fi

echo "=== 2. Resolve image digests and verify signatures"
aws ecr get-login-password | /usr/local/bin/cosign login "$REGISTRY" -u AWS --password-stdin >/dev/null
digest() {
  aws ecr batch-get-image --repository-name "weather/$1" --image-ids imageTag="$TAG" \
    --query 'images[0].imageId.imageDigest' --output text
}
BACKEND_DIGEST=$(digest backend)
FRONTEND_DIGEST=$(digest frontend)
BACKEND="$REGISTRY/weather/backend@$BACKEND_DIGEST"
FRONTEND="$REGISTRY/weather/frontend@$FRONTEND_DIGEST"
for ref in "$BACKEND" "$FRONTEND"; do
  # unsigned / tampered / missing image -> verify fails -> deploy aborts (set -e)
  if ! out=$(/usr/local/bin/cosign verify --key "$COSIGN_KEY" --insecure-ignore-tlog=true "$ref" 2>&1); then
    echo "$out" | grep -v WARNING | tail -5
    echo "SIGNATURE CHECK FAILED: $ref"
    exit 1
  fi
  echo "signature OK: $ref"
done

echo "=== 3. Manifests (deploy by digest = exactly the verified image)"
echo "${base_b64}" | base64 -d > "$WORK/base.yaml"
echo "${migrate_b64}" | base64 -d > "$WORK/migrate.yaml"
echo "${app_b64}" | base64 -d > "$WORK/app.yaml"
sed -i "s|@sha256:BACKEND_DIGEST|@$BACKEND_DIGEST|g; s|@sha256:FRONTEND_DIGEST|@$FRONTEND_DIGEST|g; s|DB_HOST_PLACEHOLDER|${db_host}|g" "$WORK"/*.yaml
if grep -qE "@sha256:[A-Z]+_DIGEST" "$WORK"/*.yaml; then echo "unreplaced image placeholder"; exit 1; fi
kubectl apply -f "$WORK/base.yaml"

echo "=== 4. Secrets Manager -> Kubernetes Secrets"
secret() { aws secretsmanager get-secret-value --secret-id "$1" --query SecretString --output text | tr -d '\n'; }
secret "${secret_admin}" | python3 -c 'import json,sys; open(sys.argv[1], "w").write(json.load(sys.stdin)["password"])' "$WORK/admin_pw"
secret "${secret_api}" > "$WORK/api_pw"
secret "${secret_collector}" > "$WORK/collector_pw"
k8s_secret() { # k8s_secret <name> <db user> <password file> [extra --from-file ...]
  name=$1; printf '%s' "$2" > "$WORK/user"; pw=$3; shift 3
  kubectl -n weather create secret generic "$name" --from-file=DB_USER="$WORK/user" \
    --from-file=DB_PASSWORD="$pw" "$@" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret $name updated"
}
k8s_secret db-migrate weather_admin "$WORK/admin_pw" \
  --from-file=API_DB_PASSWORD="$WORK/api_pw" --from-file=COLLECTOR_DB_PASSWORD="$WORK/collector_pw"
k8s_secret db-api weather_api "$WORK/api_pw"
k8s_secret db-collector weather_collector "$WORK/collector_pw"

echo "=== 5. Migrate (tables, locations, least-privilege DB users)"
kubectl -n weather delete job migrate --ignore-not-found --wait=true
kubectl apply -f "$WORK/migrate.yaml"
if ! kubectl -n weather wait --for=condition=complete job/migrate --timeout=300s; then
  kubectl -n weather logs job/migrate --tail=30 || true
  exit 1
fi

echo "=== 6. App"
kubectl apply -f "$WORK/app.yaml"
kubectl -n weather rollout status deployment/api --timeout=300s
kubectl -n weather rollout status deployment/frontend --timeout=300s

echo "=== 7. Collect now (instead of waiting up to 15 min for the CronJob)"
JOB="collector-deploy-$(date +%s)"
kubectl -n weather create job "$JOB" --from=cronjob/collector
kubectl -n weather wait --for=condition=complete "job/$JOB" --timeout=300s \
  || echo "WARNING: first collection not finished yet (the CronJob will retry)"

echo "=== Deployed $TAG"
kubectl -n weather get pods -o wide
