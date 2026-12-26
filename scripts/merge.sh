#!/usr/bin/env bash
set -euo pipefail

me=$(gh api user --jq .login)
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)

# A check that reran counts by its latest run.
prs=$(gh pr list --state open --limit 200 \
    --json number,title,url,author,isDraft,labels,reviewDecision,autoMergeRequest,statusCheckRollup,additions,deletions,changedFiles \
    --jq '[.[] | select(.isDraft | not) | {
        number, title, url,
        author: .author.login,
        labels: [.labels[].name],
        approved: (.reviewDecision == "APPROVED"),
        automerge: (.autoMergeRequest != null),
        additions, deletions, changedFiles,
        checks: (
            ([.statusCheckRollup[] | {
                name: (.name // .context),
                result: (.conclusion // .state // ""),
                status: (.status // "COMPLETED"),
                at: (.startedAt // .createdAt // "")
            }] | group_by(.name) | map(max_by(.at))) as $checks
            | if any($checks[]; .result | IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE")) then "failing"
              elif any($checks[]; .status != "COMPLETED" or (.result | IN("PENDING", "EXPECTED", ""))) then "running"
              else "green" end
        )
    }] | sort_by(.number)')
prs=$(jq --arg me "${me}" 'map(.external = (.author | IN("app/renovate", $me) | not))' <<<"${prs}")

merged=0 approved=0 skipped=0 errors=0

method() {
    # Renovate PRs keep their commit; anyone else's PR lands as one commit.
    if [[ "$1" == "app/renovate" ]]; then echo --rebase; else echo --squash; fi
}

while read -r pr; do
    number=$(jq -r .number <<<"${pr}")
    if gh pr merge "${number}" "$(method "$(jq -r .author <<<"${pr}")")"; then
        merged=$((merged + 1))
    else
        errors=$((errors + 1))
    fi
done < <(jq -c '.[] | select(.approved and (.external | not) and .checks == "green" and (.labels | index("hold") | not))' <<<"${prs}")

# Kritika's approval alone never merges an external PR.
mapfile -t pending < <(jq -c '.[] | select((.external or (.approved | not)) and (.labels | index("hold") | not))' <<<"${prs}")
held=$(jq '[.[] | select(.labels | index("hold"))] | length' <<<"${prs}")
waiting=$(jq '[.[] | select(.approved and (.external | not) and .checks != "green" and (.labels | index("hold") | not))] | length' <<<"${prs}")

kritika_verdict() {
    gh pr view "$1" --json comments \
        --jq '[.comments[] | select(.body | startswith("<!-- kritika:"))] | last | .body // ""' |
        sed -e '/^<!-- kritika:/d' -e '/^## <a /d' -e '/^<details>/,/^<\/details>/d' -e '/^<sub>/d'
}

if [[ ! -t 0 ]]; then
    skipped=${#pending[@]}
    pending=()
fi

for pr in "${pending[@]}"; do
    number=$(jq -r .number <<<"${pr}")
    author=$(jq -r .author <<<"${pr}")
    checks=$(jq -r .checks <<<"${pr}")
    automerge=$(jq -r .automerge <<<"${pr}")

    clear
    border=()
    if [[ "$(jq -r .external <<<"${pr}")" == true ]]; then
        gum style --bold --foreground 15 --background 196 --padding "0 1" "EXTERNAL: read the diff before approving"
        border=(--border-foreground 196)
    fi
    gum style --bold --border rounded --padding "0 1" "${border[@]}" \
        "#${number} $(jq -r .title <<<"${pr}")" \
        "$(jq -r '"by \(.author) · \(.labels | join(", ")) · \(.changedFiles) files +\(.additions) -\(.deletions)"' <<<"${pr}")" \
        "checks: ${checks} · auto-merge: $([[ "${automerge}" == true ]] && echo on || echo off)"
    verdict=$(kritika_verdict "${number}")
    if [[ -n "${verdict}" ]]; then
        gum format <<<"${verdict}"
    else
        gum style --faint "No Kritika review."
    fi

    actions=()
    # GitHub refuses an approval from the PR's own author.
    if [[ "${checks}" != failing && "${author}" != "${me}" ]]; then
        if [[ "${automerge}" == true ]]; then
            actions+=("Approve")
        elif [[ "${checks}" == green ]]; then
            actions+=("Approve & merge")
        else
            actions+=("Approve & enable auto-merge")
        fi
    fi
    actions+=("Show diff" "Open in browser" "Re-run Kritika" "Skip" "Quit")

    while true; do
        action=$(gum choose --header "#${number}" "${actions[@]}") || action=Quit
        case "${action}" in
            "Approve")
                gh pr review "${number}" --approve && approved=$((approved + 1)) || errors=$((errors + 1))
                break
                ;;
            "Approve & merge")
                if gh pr review "${number}" --approve && gh pr merge "${number}" "$(method "${author}")"; then
                    merged=$((merged + 1))
                else
                    errors=$((errors + 1))
                fi
                break
                ;;
            "Approve & enable auto-merge")
                if gh pr review "${number}" --approve && gh pr merge "${number}" --auto "$(method "${author}")"; then
                    approved=$((approved + 1))
                else
                    errors=$((errors + 1))
                fi
                break
                ;;
            "Show diff") gh pr diff "${number}" --color always | less -R ;;
            "Open in browser") gh pr view "${number}" --web ;;
            # The Re-run button lives on Kritika's dashboard.
            "Re-run Kritika") xdg-open "https://kritika.diaoul.io/#/a/github/${repo%%/*}/pulls/${repo}/${number}" >/dev/null 2>&1 ;;
            "Skip")
                skipped=$((skipped + 1))
                break
                ;;
            "Quit") break 2 ;;
        esac
    done
done

echo "Merged ${merged}, approved for auto-merge ${approved}, skipped ${skipped}, approved but CI not green ${waiting}, on hold ${held}, errors ${errors}."
