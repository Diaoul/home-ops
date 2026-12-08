#!/usr/bin/env -S just --justfile

set quiet
set shell := ['bash', '-euo', 'pipefail', '-c']

mod bootstrap
mod kubernetes
mod nas
mod talos

[private]
default:
    just -l

[private]
log lvl msg *args:
    gum log -t rfc3339 -s -l "{{ lvl }}" "{{ msg }}" {{ args }}

[doc('Point-in-time cluster health; exits 1 on any FAIL')]
health:
    bash "{{ justfile_dir() }}/scripts/health.sh"

[doc('Run the checks CI runs on every pull request')]
validate:
    bash scripts/kubeconform.sh kubernetes
    ! git grep -nE '^kind: Secret$' -- '*.yaml' '*.yml'
    bash scripts/renovate-sensitive.sh
    zizmor --offline .github/workflows
    yamllint .
    yamlfmt -lint "**/*.yaml"
    flate test all --path kubernetes

hold pr:
    gh pr edit "{{ pr }}" --add-label hold

[doc('Merge approved green PRs, then walk through the unapproved ones')]
merge:
    bash "{{ justfile_dir() }}/scripts/merge.sh"
