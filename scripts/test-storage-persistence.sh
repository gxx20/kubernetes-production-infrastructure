#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="${KUBE_NAMESPACE:-production}"
STATEFULSET="stateful-app"
HTTP_CLIENT="network-client"
TIMEOUT="180s"

RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
TEST_FILE="persistence-${RUN_ID}.txt"

RESTORE_REPLICAS=0

k() {
    kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"
}

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

assert_equal() {
    [[ -n "$1" && "$1" == "$2" ]] || fail "$3"
}

assert_different() {
    [[ -n "$1" && -n "$2" && "$1" != "$2" ]] || fail "$3"
}

cleanup() {
    if [[ "$RESTORE_REPLICAS" -eq 1 ]]; then
        echo "Restoring the StatefulSet to two replicas."
        k scale "statefulset/$STATEFULSET" --replicas=2 || true
        k rollout status "statefulset/$STATEFULSET" \
            --timeout="$TIMEOUT" || true
    fi
}

trap cleanup EXIT

pod_uid() {
    k get pod "$1" -o jsonpath='{.metadata.uid}'
}

volume_identity() {
    k get pvc "$1" \
        -o jsonpath='{.metadata.uid}:{.spec.volumeName}:{.status.phase}'
}

file_hash() {
    k exec "$1" -- sha256sum "/data/$TEST_FILE" \
        | awk '{print $1}'
}

write_data() {
    k exec "$1" -- sh -c \
        'umask 027; printf "%s\n" "$1" > "$2"' \
        sh "$2" "/data/$TEST_FILE"
}

check_http() {
    local pod="$1"
    local expected="$2"
    local response

    for ((attempt=1; attempt<=15; attempt++)); do
        if response=$(k exec "$HTTP_CLIENT" -- \
            wget -T 3 -qO- \
            "http://${pod}.${STATEFULSET}.${NAMESPACE}.svc.cluster.local:8080/${TEST_FILE}" \
            2>/dev/null); then

            if [[ "$response" == "$expected" ]]; then
                echo "HTTP validation passed: $pod"
                return 0
            fi
        fi

        sleep 2
    done

    fail "HTTP validation failed: $pod"
}

echo "Starting storage persistence validation."
echo "Context: $CONTEXT"
echo "Namespace: $NAMESPACE"

echo "Checking cluster connectivity."
kubectl --context "$CONTEXT" get nodes
kubectl --context "$CONTEXT" get namespace "$NAMESPACE"

echo "Checking network diagnostic client."

k wait --for=condition=Ready "pod/$HTTP_CLIENT" \
    --timeout="$TIMEOUT"

echo "Checking storage workloads."

k rollout status deployment/storage-app --timeout="$TIMEOUT"
k rollout status "statefulset/$STATEFULSET" --timeout="$TIMEOUT"

REPLICAS=$(k get statefulset "$STATEFULSET" \
    -o jsonpath='{.spec.replicas}')

assert_equal "$REPLICAS" "2" \
    "The StatefulSet must start with two replicas."

echo
echo "Test 1: Deployment data persistence"

OLD_POD=$(k get pods -l app=storage-app \
    -o jsonpath='{.items[0].metadata.name}')

OLD_UID=$(pod_uid "$OLD_POD")
VOLUME_BEFORE=$(volume_identity application-data)

write_data "$OLD_POD" "Deployment persistence test $RUN_ID"

HASH_BEFORE=$(file_hash "$OLD_POD")

START=$(date +%s)

k delete pod "$OLD_POD" --timeout="$TIMEOUT"

k rollout status deployment/storage-app \
    --timeout="$TIMEOUT"

DEPLOYMENT_RECOVERY=$(($(date +%s) - START))

NEW_POD=$(k get pods -l app=storage-app \
    -o jsonpath='{.items[0].metadata.name}')

NEW_UID=$(pod_uid "$NEW_POD")
HASH_AFTER=$(file_hash "$NEW_POD")

assert_different "$OLD_UID" "$NEW_UID" \
    "The Deployment pod was not replaced."

assert_equal "$HASH_BEFORE" "$HASH_AFTER" \
    "Deployment data integrity mismatch."

assert_equal "$VOLUME_BEFORE" \
    "$(volume_identity application-data)" \
    "Deployment storage identity changed."

echo "Deployment persistence test passed."
echo "Recovery check duration: ${DEPLOYMENT_RECOVERY}s"

echo
echo "Test 2: StatefulSet pod replacement"

DATA_0="StatefulSet pod 0 persistence test $RUN_ID"
DATA_1="StatefulSet pod 1 persistence test $RUN_ID"

write_data stateful-app-0 "$DATA_0"
write_data stateful-app-1 "$DATA_1"

HASH_0=$(file_hash stateful-app-0)
HASH_1=$(file_hash stateful-app-1)

assert_different "$HASH_0" "$HASH_1" \
    "StatefulSet data is not independent."

UID_0=$(pod_uid stateful-app-0)
UID_1=$(pod_uid stateful-app-1)

VOLUME_0=$(volume_identity data-stateful-app-0)
VOLUME_1=$(volume_identity data-stateful-app-1)

check_http stateful-app-0 "$DATA_0"
check_http stateful-app-1 "$DATA_1"

START=$(date +%s)

k delete pod stateful-app-0 --timeout="$TIMEOUT"

k rollout status "statefulset/$STATEFULSET" \
    --timeout="$TIMEOUT"

k wait --for=condition=Ready pod/stateful-app-0 \
    --timeout="$TIMEOUT"

STATEFUL_RECOVERY=$(($(date +%s) - START))

assert_different "$UID_0" "$(pod_uid stateful-app-0)" \
    "StatefulSet pod 0 was not replaced."

assert_equal "$UID_1" "$(pod_uid stateful-app-1)" \
    "StatefulSet pod 1 was unexpectedly replaced."

assert_equal "$HASH_0" "$(file_hash stateful-app-0)" \
    "Pod 0 data integrity mismatch."

assert_equal "$HASH_1" "$(file_hash stateful-app-1)" \
    "Pod 1 data integrity mismatch."

assert_equal "$VOLUME_0" \
    "$(volume_identity data-stateful-app-0)" \
    "Pod 0 storage identity changed."

assert_equal "$VOLUME_1" \
    "$(volume_identity data-stateful-app-1)" \
    "Pod 1 storage identity changed."

check_http stateful-app-0 "$DATA_0"
check_http stateful-app-1 "$DATA_1"

echo "StatefulSet replacement test passed."
echo "Recovery check duration: ${STATEFUL_RECOVERY}s"

echo
echo "Test 3: StatefulSet scaling persistence"

RESTORE_REPLICAS=1

k scale "statefulset/$STATEFULSET" --replicas=1

k wait --for=delete pod/stateful-app-1 \
    --timeout="$TIMEOUT"

assert_equal "$VOLUME_1" \
    "$(volume_identity data-stateful-app-1)" \
    "Pod 1 storage was not retained."

check_http stateful-app-0 "$DATA_0"

START=$(date +%s)

k scale "statefulset/$STATEFULSET" --replicas=2

k rollout status "statefulset/$STATEFULSET" \
    --timeout="$TIMEOUT"

k wait --for=condition=Ready pod/stateful-app-1 \
    --timeout="$TIMEOUT"

SCALE_DURATION=$(($(date +%s) - START))

RESTORE_REPLICAS=0

assert_different "$UID_1" "$(pod_uid stateful-app-1)" \
    "Pod 1 was not recreated."

assert_equal "$VOLUME_1" \
    "$(volume_identity data-stateful-app-1)" \
    "Pod 1 storage identity changed after scaling."

assert_equal "$HASH_1" "$(file_hash stateful-app-1)" \
    "Pod 1 data integrity mismatch after scaling."

assert_equal "$HASH_0" "$(file_hash stateful-app-0)" \
    "Pod 0 data integrity mismatch after scaling."

check_http stateful-app-0 "$DATA_0"
check_http stateful-app-1 "$DATA_1"

echo "StatefulSet scaling persistence test passed."
echo "Scale-up duration: ${SCALE_DURATION}s"

echo
echo "Final storage infrastructure status:"

k get deployment storage-app
k get statefulset "$STATEFULSET"
k get pods -l app=stateful-app -o wide
k get pvc

echo
echo "Removing generated test files."

k exec deployment/storage-app -- rm -f "/data/$TEST_FILE"
k exec stateful-app-0 -- rm -f "/data/$TEST_FILE"
k exec stateful-app-1 -- rm -f "/data/$TEST_FILE"

echo
echo "Storage persistence test summary:"
echo "Deployment recovery: ${DEPLOYMENT_RECOVERY}s"
echo "StatefulSet recovery: ${STATEFUL_RECOVERY}s"
echo "StatefulSet scale-up: ${SCALE_DURATION}s"
echo "All storage persistence tests passed."
