#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$ROOT_DIR"

source gitops/argocd/chart-version.env

REPOSITORY_URL="git@github.com:gxx20/kubernetes-production-infrastructure.git"
REPOSITORY_SECRET="github-private-repository"

DEPLOY_KEY="${ARGOCD_DEPLOY_KEY_FILE:-$ROOT_DIR/.local-secrets/argocd/github-deploy-key}"

kube() {
    kubectl --context "$ARGOCD_CONTEXT" "$@"
}

section() {
    printf '\n=== %s ===\n' "$1"
}

section "Preflight checks"

for command in kubectl helm python3 gh; do
    command -v "$command" >/dev/null || {
        echo "ERROR: Missing dependency: $command"
        exit 1
    }
done

python3 -c 'import yaml'

kube get --raw /readyz >/dev/null

kube get namespace monitoring >/dev/null

kube get crd podmonitors.monitoring.coreos.com >/dev/null

kube get apiservice v1beta1.metrics.k8s.io >/dev/null

if ! kube -n "$ARGOCD_NAMESPACE" \
    get secret "$REPOSITORY_SECRET" >/dev/null 2>&1; then

    if [[ ! -s "$DEPLOY_KEY" ]]; then
        echo "ERROR: Repository Secret and deploy key unavailable."
        exit 1
    fi
fi

section "Generate network policies"

TEMP_DIR="$(mktemp -d)"

trap 'rm -rf "$TEMP_DIR"' EXIT

python3 scripts/generate-argocd-network-policies.py \
    "$ARGOCD_CONTEXT" > "$TEMP_DIR/argocd-network.yaml"

python3 scripts/generate-github-egress-policy.py \
    > "$TEMP_DIR/github-egress.yaml"

section "Configure namespaces"

kube apply -f gitops/argocd/namespace.yaml

kube apply -f gitops/workloads/namespace.yaml

section "Configure RBAC and network isolation"

kube apply -f gitops/argocd/rbac.yaml

kube apply -f gitops/workloads/default-deny.yaml

kube apply -f "$TEMP_DIR/argocd-network.yaml"

kube apply -f "$TEMP_DIR/github-egress.yaml"

kube apply -f gitops/monitoring/networkpolicy.yaml

section "Configure Helm hardening plugin"

if ! helm plugin list | awk 'NR > 1 {print $1}' |
    grep -qx argocd-hardening; then

    helm plugin install "$ROOT_DIR/gitops/argocd/postrenderer"

fi

section "Install Argo CD"

helm repo add argo \
    https://argoproj.github.io/argo-helm \
    --force-update

helm repo update argo

helm upgrade --install "$ARGOCD_RELEASE" \
    "$ARGOCD_CHART" \
    --version "$ARGOCD_CHART_VERSION" \
    --kube-context "$ARGOCD_CONTEXT" \
    --namespace "$ARGOCD_NAMESPACE" \
    --values gitops/argocd/values.yaml \
    --post-renderer argocd-hardening \
    --reset-values \
    --wait \
    --wait-for-jobs \
    --timeout 15m

section "Register restricted local cluster"

kube apply -f gitops/argocd/local-cluster.yaml

section "Configure private Git repository"

if kube -n "$ARGOCD_NAMESPACE" \
    get secret "$REPOSITORY_SECRET" >/dev/null 2>&1; then

    echo "Preserving existing Git repository credentials."

else

    kube -n "$ARGOCD_NAMESPACE" \
        create secret generic "$REPOSITORY_SECRET" \
        --from-literal=type=git \
        --from-literal=name=kubernetes-production-infrastructure \
        --from-literal=url="$REPOSITORY_URL" \
        --from-file=sshPrivateKey="$DEPLOY_KEY"

fi

kube -n "$ARGOCD_NAMESPACE" \
    label secret "$REPOSITORY_SECRET" \
    argocd.argoproj.io/secret-type=repository \
    --overwrite

section "Configure GitOps project and application"

kube apply -f gitops/projects/default.yaml

kube apply -f gitops/projects/validation.yaml

kube apply -f gitops/applications/validation.yaml

kube apply -f gitops/workloads/hpa.yaml

section "Configure monitoring"

kube apply -f gitops/monitoring/podmonitors.yaml

kube apply -k gitops/monitoring/dashboards/

kube apply -k monitoring/prometheus/dashboards/

section "Check Argo CD workloads"

kube -n "$ARGOCD_NAMESPACE" rollout status \
    statefulset/argocd-application-controller \
    --timeout=180s

for component in server repo-server redis; do

    kube -n "$ARGOCD_NAMESPACE" rollout status \
        "deployment/argocd-$component" \
        --timeout=180s

done

section "Refresh application state"

kube -n "$ARGOCD_NAMESPACE" \
    annotate application gitops-nginx-validation \
    argocd.argoproj.io/refresh=hard \
    --overwrite

section "Installation summary"

kube -n "$ARGOCD_NAMESPACE" get pods

kube -n "$ARGOCD_NAMESPACE" get applications

kube -n gitops-validation get deployment,hpa,pods

echo
echo "PASS: GitOps installation procedure completed."
echo "Run GitOps validation tests to confirm reconciliation."
