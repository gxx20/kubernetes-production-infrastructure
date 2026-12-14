#!/usr/bin/env bash

set -euo pipefail

CONTEXT="${KUBE_CONTEXT:?ERROR: Set KUBE_CONTEXT explicitly}"
TRAEFIK_NAMESPACE="traefik"
TRAEFIK_CHART_VERSION="43.2.0"
GATEWAY_API_VERSION="v1.7.0"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NETWORK_DIR="$ROOT_DIR/manifests/network"

GATEWAY_API_URL="https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml"

k() {
    kubectl --context "$CONTEXT" "$@"
}

echo "Starting network infrastructure installation."
echo "Context: $CONTEXT"
echo "Checking Kubernetes connectivity."
k get nodes

echo "Checking the Nginx deployment."
k -n production rollout status deployment/nginx --timeout=120s
k -n production get service nginx

echo "Installing Gateway API ${GATEWAY_API_VERSION}."

k apply --server-side -f "$GATEWAY_API_URL"

k wait --for=condition=Established \
    crd/gatewayclasses.gateway.networking.k8s.io \
    crd/gateways.gateway.networking.k8s.io \
    crd/httproutes.gateway.networking.k8s.io \
    --timeout=120s

echo "Updating the Traefik Helm repository."

helm repo add traefik https://traefik.github.io/charts \
    --force-update

helm repo update traefik

echo "Validating the Traefik configuration."

helm template traefik traefik/traefik \
    --version "$TRAEFIK_CHART_VERSION" \
    --namespace "$TRAEFIK_NAMESPACE" \
    -f "$NETWORK_DIR/traefik-values.yaml" \
    >/dev/null

echo "Installing or updating Traefik."

helm upgrade --install traefik traefik/traefik \
    --kube-context "$CONTEXT" \
    --namespace "$TRAEFIK_NAMESPACE" \
    --create-namespace \
    --version "$TRAEFIK_CHART_VERSION" \
    -f "$NETWORK_DIR/traefik-values.yaml" \
    --wait \
    --timeout 5m

echo "Waiting for the Traefik deployment."

k -n "$TRAEFIK_NAMESPACE" rollout status \
    deployment/traefik --timeout=120s

echo "Checking Gateway API status."

k wait --for=condition=Accepted \
    gatewayclass/traefik --timeout=120s

k -n "$TRAEFIK_NAMESPACE" wait \
    --for=condition=Programmed \
    gateway/production-gateway --timeout=120s

echo "Applying the Nginx HTTP route."

k apply -f "$NETWORK_DIR/httproute.yaml"

echo
echo "Network infrastructure status:"

k -n "$TRAEFIK_NAMESPACE" get pods -o wide
k -n "$TRAEFIK_NAMESPACE" get service traefik
k get gatewayclass
k get gateway -A
k -n production describe httproute nginx-route

echo "Network configuration applied."
echo "Run the HTTP tests to validate external connectivity."
