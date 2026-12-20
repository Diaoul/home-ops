#!/usr/bin/env bash
# Usage: hermes-plugins.sh <profile>...
set -euo pipefail

profiles=("$@")

pod() { kubectl exec deploy/hermes -c app -n ai -- "$@" </dev/null; }
hermes() { pod hermes "$@" 2>&1 | grep -v -E '^$|Command helper:' || true; }

plugin_dir() {
    if [[ $1 == default ]]; then echo "/opt/data/plugins/$2"; else echo "/opt/data/profiles/$1/plugins/$2"; fi
}

updates() {
    pod hermes -p "$1" plugins check-updates --json 2>/dev/null \
        | jq -r '.[] | select(.update_available) | "\(.name) \(.current[:12]) \(.latest[:12])"'
}

check() {
    pod df -h /opt/data | tail -1 | awk '{print "volume: " $3 " used of " $2 " (" $5 ")"}'
    for p in "${profiles[@]}"; do
        echo "== $p"
        local found=
        while read -r name current latest; do
            found=1
            local dir repo
            dir=$(plugin_dir "$p" "$name")
            repo=$(pod /opt/hermes/.venv/bin/python -c 'import json, sys; print(json.load(open(sys.argv[1])).get("repo", ""))' \
                "$dir/.hermes-catalog.json" 2>/dev/null || true)
            echo "-- $name $current -> $latest${repo:+  $repo/compare/$current...$latest}"
            echo "installed dependencies:"
            pod /opt/hermes/.venv/bin/python -c '
import sys, tomllib
try:
    deps = tomllib.load(open(sys.argv[1] + "/pyproject.toml", "rb"))["project"].get("dependencies", [])
except (FileNotFoundError, KeyError):
    deps = []
print("\n".join(f"  - {d}" for d in deps) or "  (none)")' "$dir"
            # Without --yes and a terminal, Hermes prints what the update declares and declines it.
            hermes -p "$p" plugins update "$name"
        done < <(updates "$p")
        [[ -n $found ]] || echo "up to date"
    done
}

check
