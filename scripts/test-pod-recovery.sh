#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="production"
DEPLOYMENT="nginx"
TIMEOUT=120

k() {
    kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"
}

echo "Starting Nginx pod recovery validation."
echo "Context: $CONTEXT"
echo "Namespace: $NAMESPACE"

kubectl --context "$CONTEXT" get nodes >/dev/null
k rollout status "deployment/$DEPLOYMENT" --timeout=120s

EXPECTED=$(k get deployment "$DEPLOYMENT" \
    -o jsonpath='{.spec.replicas}')

POD=$(k get pods -l app=nginx \
    -o jsonpath='{.items[0].metadata.name}')

if [[ -z "$POD" ]]; then
    echo "No Nginx pod found."
    exit 1
fi

echo "Initial pod distribution:"
k get pods -l app=nginx -o wide

echo "Deleting pod: $POD"
START=$(date +%s)

k delete pod "$POD" --wait=false

while true; do
    NOW=$(date +%s)
    ELAPSED=$((NOW - START))

    READY=$(k get pods -l app=nginx \
        -o jsonpath='{range .items[*]}{.metadata.deletionTimestamp}{"|"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
        | awk -F '|' '$1 == "" && $2 == "True" {n++} END {print n+0}')

    echo "Ready replicas: $READY/$EXPECTED (${ELAPSED}s)"

    if [[ "$READY" -ge "$EXPECTED" ]]; then
        echo "Recovery completed in ${ELAPSED}s."
        break
    fi

    if [[ "$ELAPSED" -ge "$TIMEOUT" ]]; then
        echo "Recovery timeout."
        exit 1
    fi

    sleep 1
done

echo "Final pod distribution:"
k get pods -l app=nginx -o wide
