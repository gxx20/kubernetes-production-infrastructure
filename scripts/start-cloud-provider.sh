#!/usr/bin/env bash

set -euo pipefail

if [[ "${ALLOW_SHARED_CLOUD_PROVIDER:-false}" != "true" ]]; then
    echo "ERROR: Explicit authorization is required." >&2
    echo "Set ALLOW_SHARED_CLOUD_PROVIDER=true to continue." >&2
    echo "Cloud Provider KIND may manage multiple local clusters." >&2
    exit 1
fi

if ! command -v cloud-provider-kind >/dev/null 2>&1; then
    echo "ERROR: Cloud Provider KIND is not installed." >&2
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker is not available." >&2
    exit 1
fi

if ! command -v kind >/dev/null 2>&1; then
    echo "ERROR: KIND is not installed." >&2
    exit 1
fi

CLUSTERS=$(kind get clusters)

if [[ -z "$CLUSTERS" ]]; then
    echo "ERROR: No KIND clusters were found." >&2
    exit 1
fi

echo "Discovered KIND clusters:"
printf '%s\n' "$CLUSTERS"

if pgrep -f '[/]cloud-provider-kind' >/dev/null 2>&1; then
    echo "ERROR: Cloud Provider KIND is already running." >&2
    exit 1
fi

echo "Starting shared Cloud Provider KIND."
echo "Scope: local KIND clusters, not a single Kubernetes context."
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
