#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="production"

SERVICE_ACCOUNTS=(
    nginx-sa
    storage-sa
    stateful-sa
    diagnostic-sa
)

CHECKS=(
    "get secrets"
    "list secrets"
    "get pods"
    "list pods"
    "create pods"
    "delete pods"
    "create pods --subresource=exec"
    "update deployments.apps"
    "patch deployments.apps"
    "create rolebindings.rbac.authorization.k8s.io"
    "create serviceaccounts --subresource=token"
    "list nodes"
)

PASSED=0
FAILED=0
ERRORS=0

echo "Starting RBAC least privilege validation."
echo "Context: $CONTEXT"
echo "Namespace: $NAMESPACE"

kubectl --context "$CONTEXT" get nodes >/dev/null
kubectl --context "$CONTEXT" get namespace "$NAMESPACE" >/dev/null

for ACCOUNT in "${SERVICE_ACCOUNTS[@]}"; do

    echo
    echo "Checking ServiceAccount: $ACCOUNT"

    kubectl --context "$CONTEXT" \
        -n "$NAMESPACE" \
        get serviceaccount "$ACCOUNT" >/dev/null

    for CHECK in "${CHECKS[@]}"; do

        read -r -a ARGS <<< "$CHECK"

        STATUS=0

        RESULT=$(kubectl --context "$CONTEXT" \
            auth can-i "${ARGS[@]}" \
            --namespace "$NAMESPACE" \
            --as="system:serviceaccount:$NAMESPACE:$ACCOUNT" \
            --as-group=system:serviceaccounts \
            --as-group="system:serviceaccounts:$NAMESPACE" \
            --as-group=system:authenticated) || STATUS=$?

        if [[ "$RESULT" == "no" && "$STATUS" -eq 1 ]]; then
            echo "PASS: $CHECK denied"
            PASSED=$((PASSED + 1))

        elif [[ "$RESULT" == "yes" && "$STATUS" -eq 0 ]]; then
            echo "FAIL: $CHECK unexpectedly allowed"
            FAILED=$((FAILED + 1))

        else
            echo "ERROR: Unable to validate $CHECK"
            ERRORS=$((ERRORS + 1))
        fi

    done
done

echo
echo "RBAC validation summary:"
echo "Passed checks: $PASSED"
echo "Failed checks: $FAILED"
echo "Execution errors: $ERRORS"
echo "Total checks: $((PASSED + FAILED + ERRORS))"

EXPECTED=$((${#SERVICE_ACCOUNTS[@]} * ${#CHECKS[@]}))

if [[ "$PASSED" -eq "$EXPECTED" &&
      "$FAILED" -eq 0 &&
      "$ERRORS" -eq 0 ]]; then
    echo "RBAC least privilege validation passed."
else
    echo "RBAC least privilege validation failed." >&2
    exit 1
fi
