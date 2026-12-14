#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

RUN_ID="$(date -u +%Y%m%d%H%M%S)-$$"
TEST_NAMESPACE="storage-test-${RUN_ID}"

SECURE_MANIFEST="$ROOT_DIR/security/storage-provisioning-test.yaml"
STANDARD_MANIFEST="$ROOT_DIR/security/standard-storage-test.yaml"

SECURE_POD="secure-storage-test"
SECURE_PVC="secure-volume-test"

STANDARD_POD="standard-storage-test"
STANDARD_PVC="standard-volume-test"

NAMESPACE_CREATED=0
PASSED=0

kube() {
    kubectl --context "$CONTEXT" "$@"
}

test_kube() {
    kube --namespace "$TEST_NAMESPACE" "$@"
}

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

check_equal() {
    local label="$1"
    local expected="$2"
    local actual="$3"

    if [[ -z "$actual" || "$expected" != "$actual" ]]; then
        fail "$label: expected $expected, found $actual"
    fi

    printf 'PASS: %s (%s)\n' "$label" "$actual"
}

pass_test() {
    PASSED=$((PASSED + 1))
    printf 'PASS: %s\n' "$1"
}

cleanup() {
    local status=$?

    trap - EXIT

    if [[ "$NAMESPACE_CREATED" -eq 1 ]]; then
        echo "Cleaning up the temporary namespace."

        if ! kube delete namespace "$TEST_NAMESPACE" \
            --ignore-not-found=true \
            --wait=true \
            --timeout=180s; then

            echo "ERROR: Temporary namespace cleanup failed." >&2
            status=1
        fi
    fi

    exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

apply_manifest() {
    sed "s/storage-security-test/$TEST_NAMESPACE/g" "$1" \
        | kube apply -f -
}

wait_for_pod() {
    test_kube wait \
        --for=condition=Ready \
        "pod/$1" \
        --timeout=180s
}

pod_uid() {
    test_kube get pod "$1" \
        -o jsonpath='{.metadata.uid}'
}

pvc_uid() {
    test_kube get pvc "$1" \
        -o jsonpath='{.metadata.uid}'
}

pvc_volume() {
    test_kube get pvc "$1" \
        -o jsonpath='{.spec.volumeName}'
}

production_volumes() {
    kube -n production get pvc \
        application-data \
        data-stateful-app-0 \
        data-stateful-app-1 \
        -o custom-columns='NAME:.metadata.name,UID:.metadata.uid,PV:.spec.volumeName,STATUS:.status.phase' \
        --no-headers | sort
}

file_hash() {
    test_kube exec "$1" -- \
        sha256sum /data/validation.txt \
        | awk '{print $1}'
}

validate_volume() {
    local pod="$1"
    local owner="$2"
    local mode="$3"

    check_equal "Container UID" "10001" \
        "$(test_kube exec "$pod" -- id -u)"

    check_equal "Container GID" "10001" \
        "$(test_kube exec "$pod" -- id -g)"

    check_equal "Volume ownership" "$owner" \
        "$(test_kube exec "$pod" -- stat -c '%u:%g' /data)"

    check_equal "Volume permissions" "$mode" \
        "$(test_kube exec "$pod" -- stat -c '%a' /data)"
}

echo "Starting secure storage validation."
echo "Context: $CONTEXT"
echo "Test namespace: $TEST_NAMESPACE"

command -v docker >/dev/null
command -v kubectl >/dev/null

docker info >/dev/null

PRODUCTION_BEFORE=$(production_volumes)

printf '\nT1: Storage infrastructure availability\n'

kube -n local-path-storage rollout status \
    deployment/local-path-provisioner \
    --timeout=180s

VERSION=$(kube -n local-path-storage \
    exec deployment/local-path-provisioner -- \
    local-path-provisioner --version)

check_equal "Provisioner version" \
    "local-path-provisioner version v0.0.37" \
    "$VERSION"

for storage_class in secure-local standard; do
    check_equal "$storage_class provisioner" \
        "rancher.io/local-path" \
        "$(kube get storageclass "$storage_class" \
            -o jsonpath='{.provisioner}')"

    check_equal "$storage_class reclaim policy" \
        "Delete" \
        "$(kube get storageclass "$storage_class" \
            -o jsonpath='{.reclaimPolicy}')"
done

pass_test "Storage infrastructure is available"

printf '\nT2: Secure dynamic provisioning\n'

kube create namespace "$TEST_NAMESPACE" --save-config
NAMESPACE_CREATED=1

apply_manifest "$SECURE_MANIFEST"

wait_for_pod "$SECURE_POD"

check_equal "Secure PVC phase" "Bound" \
    "$(test_kube get pvc "$SECURE_PVC" \
        -o jsonpath='{.status.phase}')"

SECURE_PV=$(pvc_volume "$SECURE_PVC")
SECURE_PVC_UID=$(pvc_uid "$SECURE_PVC")
SECURE_POD_UID=$(pod_uid "$SECURE_POD")

[[ -n "$SECURE_PV" ]] || fail "Missing secure PV"
[[ -n "$SECURE_PVC_UID" ]] || fail "Missing secure PVC UID"
[[ -n "$SECURE_POD_UID" ]] || fail "Missing secure Pod UID"

SECURE_NODE=$(test_kube get pod "$SECURE_POD" \
    -o jsonpath='{.spec.nodeName}')

SECURE_PATH=$(kube get pv "$SECURE_PV" \
    -o jsonpath='{.spec.hostPath.path}')

check_equal "Secure PV StorageClass" "secure-local" \
    "$(kube get pv "$SECURE_PV" \
        -o jsonpath='{.spec.storageClassName}')"

pass_test "Secure volume provisioned"

printf '\nT3: Secure volume ownership and permissions\n'

validate_volume "$SECURE_POD" "10001:10001" "750"

pass_test "Secure volume permissions verified"

printf '\nT4: Non-root file creation\n'

TEST_CONTENT="Secure storage validation $RUN_ID"

test_kube exec "$SECURE_POD" -- sh -ec '
    test ! -e /data/validation.txt

    umask 027

    printf "%s\n" "$1" > /data/validation.txt
' sh "$TEST_CONTENT"

check_equal "File ownership" "10001:10001" \
    "$(test_kube exec "$SECURE_POD" -- \
        stat -c '%u:%g' /data/validation.txt)"

check_equal "File permissions" "640" \
    "$(test_kube exec "$SECURE_POD" -- \
        stat -c '%a' /data/validation.txt)"

check_equal "File content" "$TEST_CONTENT" \
    "$(test_kube exec "$SECURE_POD" -- \
        cat /data/validation.txt)"

SECURE_HASH=$(file_hash "$SECURE_POD")

[[ "$SECURE_HASH" =~ ^[a-f0-9]{64}$ ]] \
    || fail "Invalid SHA-256 digest"

echo "SHA-256: $SECURE_HASH"

pass_test "Non-root file creation verified"

printf '\nT5: Persistence after Pod replacement\n'

test_kube delete pod "$SECURE_POD" \
    --wait=true \
    --timeout=180s

apply_manifest "$SECURE_MANIFEST"

wait_for_pod "$SECURE_POD"

NEW_POD_UID=$(pod_uid "$SECURE_POD")

[[ -n "$NEW_POD_UID" ]] \
    || fail "Missing replacement Pod UID"

[[ "$NEW_POD_UID" != "$SECURE_POD_UID" ]] \
    || fail "Pod UID did not change"

echo "PASS: Pod UID changed"

check_equal "PVC UID preserved" "$SECURE_PVC_UID" \
    "$(pvc_uid "$SECURE_PVC")"

check_equal "PV preserved" "$SECURE_PV" \
    "$(pvc_volume "$SECURE_PVC")"

check_equal "SHA-256 preserved" "$SECURE_HASH" \
    "$(file_hash "$SECURE_POD")"

validate_volume "$SECURE_POD" "10001:10001" "750"

check_equal "File permissions preserved" "640" \
    "$(test_kube exec "$SECURE_POD" -- \
        stat -c '%a' /data/validation.txt)"

pass_test "Persistent data survived Pod replacement"

printf '\nT6: Standard StorageClass compatibility\n'

apply_manifest "$STANDARD_MANIFEST"

wait_for_pod "$STANDARD_POD"

check_equal "Standard PVC phase" "Bound" \
    "$(test_kube get pvc "$STANDARD_PVC" \
        -o jsonpath='{.status.phase}')"

STANDARD_PV=$(pvc_volume "$STANDARD_PVC")

[[ -n "$STANDARD_PV" ]] \
    || fail "Missing standard PV"

STANDARD_NODE=$(test_kube get pod "$STANDARD_POD" \
    -o jsonpath='{.spec.nodeName}')

STANDARD_PATH=$(kube get pv "$STANDARD_PV" \
    -o jsonpath='{.spec.hostPath.path}')

check_equal "Standard PV StorageClass" "standard" \
    "$(kube get pv "$STANDARD_PV" \
        -o jsonpath='{.spec.storageClassName}')"

validate_volume "$STANDARD_POD" "0:0" "777"

test_kube exec "$STANDARD_POD" -- sh -ec '
    umask 027

    printf "%s\n" "$1" > /data/validation.txt
' sh "$TEST_CONTENT"

check_equal "Standard volume file content" "$TEST_CONTENT" \
    "$(test_kube exec "$STANDARD_POD" -- \
        cat /data/validation.txt)"

pass_test "Standard StorageClass compatibility verified"

printf '\nT7: Automatic volume deletion\n'

for volume_path in "$SECURE_PATH" "$STANDARD_PATH"; do
    case "$volume_path" in
        /var/local-path-provisioner/*"$TEST_NAMESPACE"*)
            ;;
        *)
            fail "Unexpected test volume path: $volume_path"
            ;;
    esac
done

docker exec "$SECURE_NODE" test -d "$SECURE_PATH"
docker exec "$STANDARD_NODE" test -d "$STANDARD_PATH"

test_kube delete pod "$SECURE_POD" "$STANDARD_POD" \
    --wait=true \
    --timeout=180s

test_kube delete pvc "$SECURE_PVC" "$STANDARD_PVC" \
    --wait=true \
    --timeout=180s

kube wait --for=delete \
    "pv/$SECURE_PV" \
    "pv/$STANDARD_PV" \
    --timeout=180s

docker exec "$SECURE_NODE" test ! -e "$SECURE_PATH" \
    || fail "Secure volume directory still exists"

docker exec "$STANDARD_NODE" test ! -e "$STANDARD_PATH" \
    || fail "Standard volume directory still exists"

echo "PASS: Both test volume directories were removed"

pass_test "Automatic volume deletion verified"

kube delete namespace "$TEST_NAMESPACE" \
    --wait=true \
    --timeout=180s

NAMESPACE_CREATED=0

printf '\nProduction storage regression check\n'

PRODUCTION_AFTER=$(production_volumes)

check_equal "Production PVC and PV identities" \
    "$PRODUCTION_BEFORE" \
    "$PRODUCTION_AFTER"

printf '\nSecure storage validation summary\n'
printf 'Tests passed: %s/7\n' "$PASSED"

[[ "$PASSED" -eq 7 ]] \
    || fail "Not all storage tests completed"

echo "Secure storage validation completed successfully."
