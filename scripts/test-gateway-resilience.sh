#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="traefik"
DEPLOYMENT="traefik"
DOCKER_NETWORK="kind"
HOSTNAME_HTTP="nginx.production.test"

REQUEST_COUNT=60
REQUEST_INTERVAL=1
FAILURE_DELAY=5
TIMEOUT="180s"

echo "Starting gateway resilience validation."
echo "Context: $CONTEXT"
echo "Namespace: $NAMESPACE"

case "$CONTEXT" in
    kind-?*)
        KIND_CLUSTER="${CONTEXT#kind-}"
        ;;
    *)
        echo "ERROR: A KIND context is required." >&2
        exit 1
        ;;
esac

echo "KIND cluster: $KIND_CLUSTER"

kubectl --context "$CONTEXT" get nodes

KUBE_NODES=$(kubectl --context "$CONTEXT" get nodes \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' \
    | sort)

KIND_NODES=$(kind get nodes --name "$KIND_CLUSTER" | sort)

if [[ -z "$KUBE_NODES" || "$KUBE_NODES" != "$KIND_NODES" ]]; then
    echo "ERROR: Kubernetes and KIND node identities differ." >&2
    exit 1
fi

echo "Kubernetes and KIND node names match."

CLIENT_NAME="gateway-test-$$"
RESULT_FILE=$(mktemp)

k() {
    kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"
}

cleanup() {
    docker rm -f "$CLIENT_NAME" >/dev/null 2>&1 || true
    rm -f "$RESULT_FILE"
}

trap cleanup EXIT

echo "Checking gateway infrastructure."

k rollout status "deployment/$DEPLOYMENT" \
    --timeout="$TIMEOUT"

LB_CONTAINER=$(docker ps \
    --filter "label=io.x-k8s.cloud-provider-kind.loadbalancer.name=${KIND_CLUSTER}/${NAMESPACE}/traefik" \
    --format '{{.Names}}')

if [[ -z "$LB_CONTAINER" ]]; then
    echo "ERROR: LoadBalancer container not found." >&2
    exit 1
fi

if [[ $(printf '%s\n' "$LB_CONTAINER" | wc -l) -ne 1 ]]; then
    echo "ERROR: Multiple LoadBalancer containers found." >&2
    exit 1
fi

SERVICE_IP=$(k get service traefik \
    -o jsonpath='{.status.loadBalancer.ingress[0].ip}')

DOCKER_IP=$(docker inspect "$LB_CONTAINER" \
    --format '{{(index .NetworkSettings.Networks "kind").IPAddress}}')

echo "Kubernetes Service IP: $SERVICE_IP"
echo "Docker LoadBalancer IP: $DOCKER_IP"

if [[ -z "$SERVICE_IP" || "$SERVICE_IP" != "$DOCKER_IP" ]]; then
    echo "ERROR: LoadBalancer IP mismatch." >&2
    exit 1
fi

echo "PASS: LoadBalancer IP addresses match."

echo "LoadBalancer: $LB_CONTAINER"
echo "Docker network: $DOCKER_NETWORK"

echo
echo "Checking published ports."

PORT_BINDINGS=$(docker port "$LB_CONTAINER")

echo "$PORT_BINDINGS"

if [[ -z "$PORT_BINDINGS" ]]; then
    echo "ERROR: Expected administrative port mapping is missing." >&2
    exit 1
fi

PORT_PATTERN='^10000/tcp[[:space:]]+->[[:space:]]+(127\.0\.0\.1|\[::1\]):[0-9]+$'

while IFS= read -r binding; do
    if [[ ! "$binding" =~ $PORT_PATTERN ]]; then
        echo "ERROR: Unexpected port binding: $binding" >&2
        exit 1
    fi
done <<< "$PORT_BINDINGS"

if [[ -n $(docker port "$LB_CONTAINER" 80/tcp 2>/dev/null || true) ]] ||
   [[ -n $(docker port "$LB_CONTAINER" 443/tcp 2>/dev/null || true) ]]; then
    echo "ERROR: Application ports must not be published." >&2
    exit 1
fi

echo "Port publication validation passed."

echo
echo "Starting isolated HTTP test client."

docker run -d --rm \
    --name "$CLIENT_NAME" \
    --network "$DOCKER_NETWORK" \
    --user 10001:10001 \
    --cap-drop ALL \
    --security-opt no-new-privileges:true \
    --read-only \
    busybox:1.37 \
    sleep infinity >/dev/null

docker exec "$CLIENT_NAME" \
    wget -T 5 -qO- \
    --header="Host: $HOSTNAME_HTTP" \
    "http://${LB_CONTAINER}:80/" >/dev/null

TARGET_POD=$(k get pods \
    -l app.kubernetes.io/name=traefik \
    --field-selector=status.phase=Running \
    -o jsonpath='{.items[0].metadata.name}')

if [[ -z "$TARGET_POD" ]]; then
    echo "ERROR: No Traefik pod found." >&2
    exit 1
fi

echo "Target pod: $TARGET_POD"

echo
echo "Starting $REQUEST_COUNT HTTP requests."

docker exec "$CLIENT_NAME" sh -c '
    target="$1"
    host="$2"
    count="$3"
    interval="$4"

    i=1

    while [ "$i" -le "$count" ]; do
        timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)

        if response=$(wget -T 5 -S -O- \
            --header="Host: $host" \
            "http://$target:80/" 2>&1) &&
            printf "%s\n" "$response" |
                grep -q "HTTP/1.1 200 OK" &&
            printf "%s\n" "$response" |
                grep -q "Welcome to nginx"; then

            printf "%s Request %02d OK\n" "$timestamp" "$i"
        else
            printf "%s Request %02d FAILED\n" "$timestamp" "$i"
        fi

        i=$((i + 1))

        if [ "$i" -le "$count" ]; then
            sleep "$interval"
        fi
    done
' sh "$LB_CONTAINER" "$HOSTNAME_HTTP" \
    "$REQUEST_COUNT" "$REQUEST_INTERVAL" \
    > "$RESULT_FILE" 2>&1 &

REQUEST_PID=$!

sleep "$FAILURE_DELAY"

echo
echo "Deleting Traefik pod at $(date -u +%Y-%m-%dT%H:%M:%SZ)"

START=$(date +%s)

k delete pod "$TARGET_POD" --timeout="$TIMEOUT"

k rollout status "deployment/$DEPLOYMENT" \
    --timeout="$TIMEOUT"

RECOVERY_DURATION=$(($(date +%s) - START))

echo "Gateway recovery check: ${RECOVERY_DURATION}s"
echo "Recovery completed at $(date -u +%Y-%m-%dT%H:%M:%SZ)"

wait "$REQUEST_PID"

echo
echo "HTTP request results:"

cat "$RESULT_FILE"

SUCCESS_COUNT=$(grep -c ' OK$' "$RESULT_FILE" || true)
FAILURE_COUNT=$(grep -c ' FAILED$' "$RESULT_FILE" || true)

READY_REPLICAS=$(k get deployment "$DEPLOYMENT" \
    -o jsonpath='{.status.readyReplicas}')

echo
echo "Gateway resilience test summary:"
echo "Total expected requests: $REQUEST_COUNT"
echo "Successful requests: $SUCCESS_COUNT"
echo "Failed requests: $FAILURE_COUNT"
echo "Ready Traefik replicas: $READY_REPLICAS"
echo "Recovery check duration: ${RECOVERY_DURATION}s"

if [[ "$SUCCESS_COUNT" -eq "$REQUEST_COUNT" &&
      "$FAILURE_COUNT" -eq 0 &&
      "$READY_REPLICAS" -eq 2 ]]; then
    echo "Gateway resilience test passed."
else
    echo "Gateway resilience test failed." >&2
    exit 1
fi
