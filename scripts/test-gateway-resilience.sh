#!/usr/bin/env bash

set -euo pipefail

CONTEXT="kind-production-lab"
NAMESPACE="traefik"
DEPLOYMENT="traefik"
HOST="nginx.production.test"
REQUESTS=60
LOG_FILE=$(mktemp)

k() {
    kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"
}

trap 'rm -f "$LOG_FILE"' EXIT

LB_CONTAINER=$(docker ps \
    --filter "label=io.x-k8s.cloud-provider-kind.loadbalancer.name=production-lab/traefik/traefik" \
    --format '{{.Names}}')

if [[ -z "$LB_CONTAINER" ]]; then
    echo "Load balancer container not found."
    exit 1
fi

HTTP_PORT=$(docker port "$LB_CONTAINER" 80/tcp \
    | head -n 1 | awk -F: '{print $NF}')

if [[ -z "$HTTP_PORT" ]]; then
    echo "HTTP port mapping not found."
    exit 1
fi

k rollout status "deployment/$DEPLOYMENT" --timeout=120s

POD=$(k get pods \
    -l app.kubernetes.io/name=traefik \
    -o jsonpath='{.items[0].metadata.name}')

if [[ -z "$POD" ]]; then
    echo "No Traefik pod found."
    exit 1
fi

echo "Load balancer: $LB_CONTAINER"
echo "Published HTTP port: $HTTP_PORT"
echo "Initial Traefik pod distribution:"
k get pods -l app.kubernetes.io/name=traefik -o wide

echo "Starting external HTTP requests."

(
    for ((i=1; i<=REQUESTS; i++)); do
        CODE=$(curl --silent --show-error \
            --noproxy '*' \
            --connect-timeout 2 \
            --max-time 3 \
            --output /dev/null \
            --write-out '%{http_code}' \
            --resolve "$HOST:$HTTP_PORT:127.0.0.1" \
            "http://$HOST:$HTTP_PORT/" \
            2>/dev/null) || CODE="000"

        echo "$(date -u '+%H:%M:%S') HTTP $CODE"
        sleep 1
    done
) > "$LOG_FILE" &

CLIENT_PID=$!

sleep 5

echo "Deleting Traefik pod: $POD"
echo "Deletion started at: $(date -u '+%H:%M:%S UTC')"

START=$(date +%s)
RECOVERY_STATUS=0

k delete pod "$POD" --wait=false

if ! k wait --for=delete "pod/$POD" --timeout=120s; then
    RECOVERY_STATUS=1
fi

if ! k rollout status "deployment/$DEPLOYMENT" --timeout=120s; then
    RECOVERY_STATUS=1
fi

END=$(date +%s)
ELAPSED=$((END - START))

echo "Recovery check ended at: $(date -u '+%H:%M:%S UTC')"
echo "Recovery check duration: ${ELAPSED}s"

echo "Final Traefik pod distribution:"
k get pods -l app.kubernetes.io/name=traefik -o wide

wait "$CLIENT_PID"

echo
echo "HTTP request results:"
cat "$LOG_FILE"

SUCCESS=$(awk '$3 == "200" {n++} END {print n+0}' "$LOG_FILE")
FAILED=$(awk '$3 != "200" {n++} END {print n+0}' "$LOG_FILE")
TOTAL=$((SUCCESS + FAILED))

echo
echo "Test summary:"
echo "Total requests: $TOTAL"
echo "Successful requests: $SUCCESS"
echo "Failed requests: $FAILED"
echo "Recovery check duration: ${ELAPSED}s"

if [[ "$TOTAL" -ne "$REQUESTS" || "$FAILED" -ne 0 || "$RECOVERY_STATUS" -ne 0 ]]; then
    echo "Gateway resilience test failed."
    exit 1
fi

echo "Gateway resilience test passed."
