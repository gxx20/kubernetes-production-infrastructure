# Continuous Integration and GitOps Delivery

## 1. Objective

This phase automates infrastructure validation using
GitHub Actions while keeping application delivery
under the responsibility of Argo CD.

## 2. Continuous Integration

The Infrastructure CI workflow runs on an Ubuntu
GitHub-hosted runner.

It supports automatic execution on pushes to main,
pull requests and manual execution.

The pipeline validates:

- YAML and JSON syntax.
- Python code using Ruff.
- Bash script syntax.
- Helm chart linting and rendering.
- Kustomize manifest rendering.
- Git secret detection using Gitleaks.

The same validation script can be executed locally:

    bash scripts/validate-ci.sh

## 3. Continuous Delivery

Argo CD independently monitors the Git repository
and reconciles the validation application.

GitHub Actions does not require Kubernetes credentials
or direct access to the cluster.

## 4. Security and Cost Control

The workflow uses read-only repository permissions,
SHA-pinned checkout and disabled credential persistence.

Each job has a five-minute timeout.

No additional cloud infrastructure, permanent runner
or paid GitHub feature is required.

Usage must remain within the GitHub Free allowance,
with additional paid consumption disabled.

## 5. Experimental Results

The first GitHub Actions execution completed successfully.

| Check | Result |
|---|---|
| YAML and JSON files | 113 validated |
| Python validation | Passed |
| Bash syntax | Passed |
| Helm validation | Passed |
| Kustomize configurations | 13 validated |
| Gitleaks scan | Passed |
| Total workflow duration | 23 seconds |

First successful commit: 238e2b0.

## 6. Limitations

The pipeline performs static validation and rendering
rather than full Kubernetes integration testing.

The default checkout uses a shallow Git history.
The CI secret scan does not cover the complete history.

Argo CD synchronization is not gated by CI completion.
Paid branch protection features are not required
for this personal academic project.

## 7. Conclusion

The implementation demonstrates continuous integration
and declarative GitOps delivery with a lightweight
workflow suitable for a Master's-level infrastructure
laboratory.
