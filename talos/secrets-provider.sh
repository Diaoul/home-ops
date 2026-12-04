#!/usr/bin/env bash
# Refuses `put`: topf calls it when `get` finds no bundle, with new keys that would lock it out
# of the live cluster.
set -euo pipefail

if [[ "${1:-} ${2:-}" != "secrets get" ]]; then
    echo "secrets-provider: only 'secrets get' is supported, see talos/README.md" >&2
    exit 1
fi

BWS_ACCESS_TOKEN=$(<"$(dirname "${BASH_SOURCE[0]}")/bitwarden.key")
export BWS_ACCESS_TOKEN
export BWS_SERVER_URL=https://vault.bitwarden.eu

bws secret list --output json | jq -ej '
    [.[] | select(.key == "talos")]
    | if length == 1 then .[0].value else error("found \(length) secrets named talos, expected 1") end'
