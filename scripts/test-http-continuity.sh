#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="production"
CLIENT="network-client"
URL="http://nginx.production.svc.cluster.local"
REQUESTS=40

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE=$(mktemp)

k() {
    kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"
}

cleanup() {
    rm -f "$LOG_FILE"
}

trap cleanup EXIT

echo "Preparing HTTP continuity validation."
echo "Context: $CONTEXT"
echo "Namespace: $NAMESPACE"

kubectl --context "$CONTEXT" get nodes >/dev/null

if ! k get pod "$CLIENT" >/dev/null; then
    echo "ERROR: The hardened network client is unavailable." >&2
    echo "Deploy manifests/network/network-client.yaml first." >&2
    exit 1
fi

k wait --for=condition=Ready \
    "pod/$CLIENT" --timeout=120s

echo "Starting HTTP continuity test."

k exec "$CLIENT" -- sh -c '
    url="$1"
    requests="$2"
    i=1

    while [ "$i" -le "$requests" ]; do
        timestamp=$(date "+%H:%M:%S")

        if wget -q -T 2 -O /dev/null "$url"; then
            echo "$timestamp HTTP OK"
        else
            echo "$timestamp HTTP FAILED"
        fi

        i=$((i + 1))
        sleep 1
    done
' sh "$URL" "$REQUESTS" > "$LOG_FILE" &

CLIENT_PID=$!

sleep 5

echo "Starting pod recovery test."
echo "Deletion test started at: $(date -u '+%H:%M:%S UTC')"

RECOVERY_STATUS=0

KUBE_CONTEXT="$CONTEXT" \
    "$SCRIPT_DIR/test-pod-recovery.sh" || RECOVERY_STATUS=$?

echo "Recovery test ended at: $(date -u '+%H:%M:%S UTC')"

wait "$CLIENT_PID"

echo
echo "HTTP request results:"
cat "$LOG_FILE"

SUCCESS=$(awk '/HTTP OK$/ {n++} END {print n+0}' "$LOG_FILE")
FAILED=$(awk '/HTTP FAILED$/ {n++} END {print n+0}' "$LOG_FILE")
TOTAL=$((SUCCESS + FAILED))

echo
echo "Test summary:"
echo "Total requests: $TOTAL"
echo "Successful requests: $SUCCESS"
echo "Failed requests: $FAILED"

if [[ "$TOTAL" -ne "$REQUESTS" ]]; then
    echo "Unexpected request count."
    exit 1
fi

if [[ "$FAILED" -ne 0 || "$RECOVERY_STATUS" -ne 0 ]]; then
    echo "Continuity test failed."
    exit 1
fi

echo "Continuity test passed."
