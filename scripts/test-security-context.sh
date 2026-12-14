#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="${KUBE_NAMESPACE:-production}"
EXPECTED_UID="${EXPECTED_UID:-10001}"
EXPECTED_GID="${EXPECTED_GID:-10001}"

PASSED=0
FAILED=0
TOTAL=0

OUTPUT_DIR=$(mktemp -d)
trap 'rm -rf -- "$OUTPUT_DIR"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

kube() {
    kubectl --context "$CONTEXT" --namespace "$NAMESPACE" "$@"
}

check_pod() {
    local pod="$1"
    local writable_directory="$2"
    local output_file="$OUTPUT_DIR/output.log"
    local status=0

    TOTAL=$((TOTAL + 1))
    printf '\nTesting pod: %s\n' "$pod"

    kube exec -i "$pod" -- sh -s -- \
        "$EXPECTED_UID" "$EXPECTED_GID" "$writable_directory" \
        > "$output_file" 2>&1 <<'REMOTE' || status=$?
set -eu

expected_uid="$1"
expected_gid="$2"
writable_directory="$3"

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

check_equal() {
    if [ "$3" != "$2" ]; then
        fail "$1: expected $2, found $3"
    fi
    printf 'PASS: %s (%s)\n' "$1" "$3"
}

process_field() {
    awk -v field="$1:" '$1 == field { print $2 }' /proc/1/status
}

check_equal "Container UID" "$expected_uid" "$(id -u)"
check_equal "Container GID" "$expected_gid" "$(id -g)"
check_equal "PID 1 UID" "$expected_uid" "$(process_field Uid)"
check_equal "PID 1 GID" "$expected_gid" "$(process_field Gid)"

for field in CapInh CapPrm CapEff CapBnd CapAmb; do
    check_equal "$field" "0000000000000000" "$(process_field "$field")"
done

check_equal "NoNewPrivs" "1" "$(process_field NoNewPrivs)"
check_equal "Seccomp" "2" "$(process_field Seccomp)"

token_path="/var/run/secrets/kubernetes.io/serviceaccount/token"
if [ -e "$token_path" ]; then
    fail "ServiceAccount token is mounted"
fi
echo "PASS: ServiceAccount token is not mounted at the default path"

root_options=$(awk '$2 == "/" { print $4 }' /proc/mounts)
case ",$root_options," in
    *,ro,*) echo "PASS: Root filesystem is read-only" ;;
    *) fail "Root filesystem is not read-only" ;;
esac

if [ -n "$writable_directory" ]; then
    directory_options=$(awk -v path="$writable_directory" \
        '$2 == path { print $4 }' /proc/mounts)
    case ",$directory_options," in
        *,rw,*) printf 'PASS: %s is mounted read-write\n' "$writable_directory" ;;
        *) fail "$writable_directory is not mounted read-write" ;;
    esac

    umask 027
    test_file=$(mktemp "$writable_directory/security-context.XXXXXX")
    trap 'rm -f "$test_file"' EXIT
    printf '%s\n' "Security context validation" > "$test_file"
    check_equal "Writable directory content" \
        "Security context validation" "$(cat "$test_file")"
    rm -f "$test_file"
    trap - EXIT
    printf 'PASS: Temporary file removed from %s\n' "$writable_directory"
fi

if [ "$writable_directory" = "/data" ]; then
    check_equal "Volume ownership" "$expected_uid:$expected_gid" \
        "$(stat -c '%u:%g' /data)"
    check_equal "Volume permissions" "750" "$(stat -c '%a' /data)"
fi

printf '%s\n' SECURITY_CONTEXT_CHECKS_COMPLETED
REMOTE

    cat "$output_file"

    if [[ "$status" -ne 0 ]]; then
        FAILED=$((FAILED + 1))
        printf 'FAIL: Pod %s (remote exit status %s)\n' "$pod" "$status" >&2
    elif ! grep -Fxq 'SECURITY_CONTEXT_CHECKS_COMPLETED' "$output_file"; then
        FAILED=$((FAILED + 1))
        printf 'FAIL: Missing completion marker for %s\n' "$pod" >&2
    else
        PASSED=$((PASSED + 1))
        printf 'PASS: Pod %s\n' "$pod"
    fi
}

check_workload() {
    local selector="$1"
    local writable_directory="$2"
    local expected_count="$3"
    local pods pod
    local count=0

    printf '\nChecking workload: %s\n' "$selector"

    if ! pods=$(kube get pods -l "$selector" \
        --field-selector=status.phase=Running \
        -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'); then
        printf 'FAIL: Could not list pods for %s\n' "$selector" >&2
        FAILED=$((FAILED + 1))
        return
    fi

    if [[ -z "$pods" ]]; then
        printf 'FAIL: No running pods found for %s\n' "$selector" >&2
        FAILED=$((FAILED + 1))
        return
    fi

    while IFS= read -r pod; do
        [[ -n "$pod" ]] || continue
        count=$((count + 1))
        check_pod "$pod" "$writable_directory"
    done <<< "$pods"

    if [[ "$count" -ne "$expected_count" ]]; then
        printf 'FAIL: %s expected %s pods, found %s\n' \
            "$selector" "$expected_count" "$count" >&2
        FAILED=$((FAILED + 1))
    fi
}

printf 'Starting SecurityContext validation.\nContext: %s\nNamespace: %s\n' \
    "$CONTEXT" "$NAMESPACE"

check_workload "app=nginx" "/tmp" 3
check_workload "app=storage-app" "/data" 1
check_workload "app=stateful-app" "/data" 2
check_workload "app=network-client" "" 1

printf '\nSecurityContext validation summary\n'
printf 'Pods tested: %s\n' "$TOTAL"
printf 'Pods passed: %s\n' "$PASSED"
printf 'Failures:    %s\n' "$FAILED"

if [[ "$FAILED" -ne 0 || "$TOTAL" -ne 7 || "$PASSED" -ne 7 ]]; then
    echo "SecurityContext validation failed."
    exit 1
fi

echo "SecurityContext validation completed successfully."
