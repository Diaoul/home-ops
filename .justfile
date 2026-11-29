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
        while IFS=$'\t' read -r pr state approved; do
            # kritika never approves a major, so those merge on the user's own reading.
            if [[ "${state}" == "green" && "${type}" != "major" && "${approved}" != "true" ]]; then
                state=unapproved
            fi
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
            --author app/kornandon \
            --label "type/${type}" \
            --state open \
            --json number,labels,statusCheckRollup,latestReviews \
            --jq '.[] | [.number, (
                if ([.labels[].name] | index("hold")) then "hold"
                else [.statusCheckRollup[] | (.conclusion // .state // "")] as $r
                    | [.statusCheckRollup[] | (.status // "COMPLETED")] as $s
                    | if any($r[]; IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE")) then "failing"
                      elif any($s[]; . != "COMPLETED") or any($r[]; IN("PENDING", "EXPECTED", "")) then "pending"
                      else "green" end
                end), any(.latestReviews[]; .author.login == "barnour" and .state == "APPROVED")] | @tsv')
    done

    echo "Merged ${merged}. Not merged: ${hold} on hold, ${failing} failing CI, ${pending} CI still running, ${unapproved} not approved by kritika, ${errors} merge errors."
    if [[ -z "{{ type }}" ]]; then
        majors=$(gh pr list --author app/kornandon --label type/major --state open --json number --jq length)
        if (( majors > 0 )); then
            echo "Skipped ${majors} major updates; merge them with: just merge major"
        fi
    fi
