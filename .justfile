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

[private]
template file *args:
    minijinja-cli "{{ file }}" {{ args }} | op inject

[doc('Point-in-time cluster health; exits 1 on any FAIL')]
health:
    bash "{{ justfile_dir() }}/scripts/health.sh"

[doc('Run the checks CI runs on every pull request')]
validate:
    bash scripts/kubeconform.sh kubernetes
    bash scripts/sops-encrypted.sh
    bash scripts/renovate-sensitive.sh
    yamllint .
    yamlfmt -lint "**/*.yaml"
    flate test all --path kubernetes

hold pr:
    gh pr edit "{{ pr }}" --add-label hold

merge type="":
    #!/usr/bin/env bash
    set -euo pipefail

    if [[ -n "{{ type }}" ]]; then
        if [[ ! "{{ type }}" =~ ^(digest|patch|minor|major)$ ]]; then
            echo "Error: type must be one of: digest, patch, minor, major"
            exit 1
        fi
        types=("{{ type }}")
    else
        types=("digest" "patch" "minor")
    fi

    merged=0 hold=0 failing=0 pending=0 unapproved=0 errors=0
    for type in "${types[@]}"; do
        while IFS=$'\t' read -r pr state; do
            case "${state}" in
                unapproved) unapproved=$((unapproved + 1)) ;;
                hold) hold=$((hold + 1)) ;;
                failing) failing=$((failing + 1)) ;;
                pending) pending=$((pending + 1)) ;;
                green)
                    if gh pr merge "${pr}" --rebase; then
                        merged=$((merged + 1))
                    else
                        errors=$((errors + 1))
                    fi
                    ;;
            esac
        done < <(gh pr list \
            --author app/renovate \
            --label "type/${type}" \
            --state open \
            --json number,labels,statusCheckRollup \
            --jq '.[] | [.number, (
                if ([.labels[].name] | index("hold")) then "hold"
                # A check that reran, such as Hold on each label Renovate adds, counts by its latest run.
                else [.statusCheckRollup[] | {
                        name: (.name // .context),
                        result: (.conclusion // .state // ""),
                        status: (.status // "COMPLETED"),
                        at: (.startedAt // .createdAt // "")
                    }] | group_by(.name) | map(max_by(.at)) as $checks
                    | [$checks[] | select(.result | IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE")) | .name] as $failed
                    | if $failed == ["Approval"] then "unapproved"
                      elif $failed != [] then "failing"
                      elif all($checks[]; .name != "Approval") then "unapproved"
                      elif any($checks[]; .status != "COMPLETED" or (.result | IN("PENDING", "EXPECTED", ""))) then "pending"
                      else "green" end
                end)] | @tsv')
    done

    echo "Merged ${merged}. Not merged: ${hold} on hold, ${failing} failing CI, ${pending} CI still running, ${unapproved} approved by neither kritika nor you, ${errors} merge errors."
    if [[ -z "{{ type }}" ]]; then
        majors=$(gh pr list --author app/renovate --label type/major --state open --json number --jq length)
        if (( majors > 0 )); then
            echo "Skipped ${majors} major updates; merge them with: just merge major"
        fi
    fi
