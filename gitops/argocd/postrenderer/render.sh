#!/usr/bin/env bash

set -euo pipefail

exec python3 -c '
import sys
import yaml

documents = list(yaml.safe_load_all(sys.stdin))
retained = []

for document in documents:
    if document is None:
        continue

    kind = document.get("kind")
    name = document.get("metadata", {}).get("name")

    if (
        name == "argocd-applicationset-controller"
        and kind in {"Role", "RoleBinding"}
    ):
        continue

    retained.append(document)

yaml.safe_dump_all(
    retained,
    sys.stdout,
    sort_keys=False,
    explicit_start=True
)
'
