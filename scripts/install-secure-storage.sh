#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
NAMESPACE="local-path-storage"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STORAGE_DIR="$ROOT_DIR/manifests/storage"

kube() {
    kubectl --context "$CONTEXT" "$@"
}

echo "Checking Kubernetes cluster connectivity."
kube get nodes

echo "Checking the existing local path provisioner."
kube -n "$NAMESPACE" get deployment local-path-provisioner

echo "Validating the provisioner configuration patches."

kube -n "$NAMESPACE" patch configmap local-path-config \
    --type=merge \
    --patch-file "$STORAGE_DIR/provisioner-config-patch.yaml" \
    --dry-run=server

kube -n "$NAMESPACE" patch deployment local-path-provisioner \
    --type=strategic \
    --patch-file "$STORAGE_DIR/provisioner-upgrade-patch.yaml" \
    --dry-run=server

kube apply \
    --dry-run=server \
    -f "$STORAGE_DIR/secure-storageclass.yaml"

echo "Applying the secure storage configuration."

CONFIG_RESULT=$(kube -n "$NAMESPACE" patch configmap local-path-config \
    --type=merge \
    --patch-file "$STORAGE_DIR/provisioner-config-patch.yaml")

echo "$CONFIG_RESULT"

DEPLOYMENT_RESULT=$(kube -n "$NAMESPACE" patch deployment local-path-provisioner \
    --type=strategic \
    --patch-file "$STORAGE_DIR/provisioner-upgrade-patch.yaml")

echo "$DEPLOYMENT_RESULT"

if [[ "$CONFIG_RESULT" != *"(no change)"* ]] &&
   [[ "$DEPLOYMENT_RESULT" == *"(no change)"* ]]; then
    echo "Restarting the provisioner to reload its configuration."
    kube -n "$NAMESPACE" rollout restart deployment/local-path-provisioner
fi

echo "Waiting for the provisioner."

kube -n "$NAMESPACE" rollout status deployment/local-path-provisioner \
    --timeout=300s

echo "Creating the secure StorageClass."

kube apply -f "$STORAGE_DIR/secure-storageclass.yaml"

echo "Checking the installed provisioner version."

VERSION=$(kube -n "$NAMESPACE" exec deployment/local-path-provisioner -- \
    local-path-provisioner --version)

echo "$VERSION"

if [[ "$VERSION" != *"v0.0.37"* ]]; then
    echo "ERROR: Unexpected provisioner version."
    exit 1
fi

echo "Storage infrastructure status."

kube get storageclass
kube get pv

echo "Secure storage installation completed successfully."
