#!/usr/bin/env bash

set -euo pipefail

CONTEXT="kind-production-lab"

if ! command -v cloud-provider-kind >/dev/null 2>&1; then
    echo "ERROR: Cloud Provider KIND is not installed." >&2
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker is not available." >&2
    exit 1
fi

if ! kubectl --context "$CONTEXT" get nodes >/dev/null; then
    echo "ERROR: The Kubernetes cluster is not accessible." >&2
    exit 1
fi

if pgrep -f '[/]cloud-provider-kind' >/dev/null 2>&1; then
    echo "ERROR: Cloud Provider KIND is already running." >&2
    exit 1
fi

echo "Starting Cloud Provider KIND."
echo "Gateway API management: disabled"
echo "Default ingress controller: disabled"
echo "Application port mapping: disabled"
echo
echo "Prerequisite: Docker Desktop port binding must be Local only."
echo "Administrative port bindings must be verified after startup."

exec sudo "$(command -v cloud-provider-kind)" \
    --gateway-channel=disabled \
    --enable-default-ingress=false \
    --enable-lb-port-mapping=false
