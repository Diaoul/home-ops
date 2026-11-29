#!/usr/bin/env bash
set -euo pipefail

file=.renovate/sensitive.json5
status=0

mapfile -t globs < <(grep -oE '^\s*"[^"]+",' "${file}" | sed -E 's/^\s*"([^"]+)",$/\1/')
if (( ${#globs[@]} == 0 )); then
    echo "${file}: no matchFileNames entries found"
    exit 1
fi

for glob in "${globs[@]}"; do
    if [[ "${glob}" != */'**' ]]; then
        echo "${file}: ${glob} is not of the form <directory>/**"
        status=1
    elif [[ -z "$(git ls-files -- "${glob%/\*\*}" | head -n1)" ]]; then
        echo "${file}: ${glob} matches no tracked file"
        status=1
    fi
done

exit "${status}"
