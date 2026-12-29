#!/bin/sh
# Org release rules (not drip's). Three entry points:
#
#   preflight  (pull requests) the PR must carry a level label, and main must be in a
#              valid state before anything merges:
#              main's version equals the latest release tag, ordinary PRs leave `version`
#              alone, a release/vX PR carries exactly X (newer than the latest tag), and
#              `drip check --no-snapshots` passes.
#   release    (push to main) after an ordinary merge: collect the level labels of every
#              PR merged into it (bump PRs carry their upstream's label), compute the next
#              version from the latest tag, and open release/vX (version bump only, labelled,
#              auto-merge). After a release/vX merge: tag it, `drip update-self`,
#              `drip propagate`, and label the opened bump PRs with this release's labels so
#              the origin repo's label carries downstream.
#
# Levels: breaking/release -> major, feature -> minor, revision or none -> patch.
set -eu

LEVEL_LABELS="breaking release feature revision"
RELEASE_PREFIX="release/v"

fail() { echo "release: $*" >&2; exit 1; }
manifest_version() { sed -n 's/^    version: "\([0-9][0-9.]*\)"$/\1/p' | head -n 1; }
latest_release() {
    v=$(git tag --list 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1)
    v=${v#v}
    echo "${v:-0.0.0}"
}
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }
level_labels() { # keep level labels only, deduplicated; none -> revision
    out=""
    for l in $1; do
        case " $LEVEL_LABELS " in *" $l "*) case " $out " in *" $l "*) ;; *) out="$out $l" ;; esac ;; esac
    done
    echo "${out:- revision}" | sed 's/^ //'
}
level_of() {
    level="patch"
    for l in $1; do
        case "$l" in
            breaking|release) level=major ;;
            feature) [ "$level" = major ] || level=minor ;;
        esac
    done
    echo "$level"
}
bump() { # version level
    major=${1%%.*}; rest=${1#*.}; minor=${rest%%.*}; patch=${rest#*.}
    case "$2" in
        major) echo "$((major + 1)).0.0" ;;
        minor) echo "$major.$((minor + 1)).0" ;;
        *) echo "$major.$minor.$((patch + 1))" ;;
    esac
}
bot_identity() {
    git config user.name "github-actions[bot]"
    git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
}

preflight() {
    : "${BASE_REF:?}" "${HEAD_REF:?}" "${PR_NUMBER:?}"
    # Every pull request must carry a level label (the origin of the release level).
    pr_labels=$(gh api "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/labels" --jq '.[].name' | tr '\n' ' ')
    found=""
    for l in $pr_labels; do
        case " $LEVEL_LABELS " in *" $l "*) found="$found $l" ;; esac
    done
    [ -n "$found" ] || fail "pull request #$PR_NUMBER has no level label: add one of: $LEVEL_LABELS"
    git fetch -q --tags --force origin "$BASE_REF"
    last=$(latest_release)
    base=$(git show "origin/$BASE_REF:package.blood" | manifest_version)
    head=$(manifest_version < package.blood)
    [ "$base" = "$last" ] || fail "$BASE_REF is at $base but the latest release is v$last: a release is in flight (or $BASE_REF was edited); re-run once it lands"
    case "$HEAD_REF" in
        "$RELEASE_PREFIX"*)
            want=${HEAD_REF#"$RELEASE_PREFIX"}
            [ "$head" = "$want" ] || fail "release branch $HEAD_REF must set version $want (found $head)"
            newer "$head" "$last" || fail "release $head is not newer than v$last"
            ;;
        *)
            [ "$head" = "$base" ] || fail "do not change version in a pull request (CI sets it on release): $base -> $head"
            ;;
    esac
    drip check --no-snapshots
    echo "preflight ok: $BASE_REF at v$last"
}

merged_pr() { # "<number> <head ref>" of the PR merged as HEAD, or empty
    gh api "repos/$GITHUB_REPOSITORY/commits/$(git rev-parse HEAD)/pulls" \
        --jq '[.[] | select(.merged_at != null)] | first | select(. != null) | "\(.number) \(.head.ref)"'
}

collect_labels() { # labels of every PR whose commits came in with this merge
    commits=$(git rev-list "HEAD^1..HEAD" 2>/dev/null || git rev-parse HEAD)
    all=""
    for c in $commits; do
        all="$all $(gh api "repos/$GITHUB_REPOSITORY/commits/$c/pulls" --jq '.[].labels[].name' | tr '\n' ' ')"
    done
    level_labels "$all"
}

prepare() { # $1 = merged PR number
    last=$(latest_release)
    current=$(manifest_version < package.blood)
    [ "$current" = "$last" ] || fail "main is at $current but the latest release is v$last; fix main before releasing"
    labels=$(collect_labels)
    level=$(level_of "$labels")
    target=$(bump "$last" "$level")
    branch="$RELEASE_PREFIX$target"
    # Race guards: another release job (or a re-run) may already own this version.
    if git rev-parse -q --verify "refs/tags/v$target" >/dev/null; then echo "v$target already released"; exit 0; fi
    if git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then echo "$branch already open"; exit 0; fi
    echo "labels: $labels -> $level: v$last -> v$target"
    bot_identity
    git checkout -q -b "$branch"
    sed -i "s/^    version: \"[0-9][0-9.]*\"$/    version: \"$target\"/" package.blood
    git commit -q -am "release v$target"
    git push -q origin "$branch"
    flags=""
    for l in $labels; do flags="$flags --label $l"; done
    # shellcheck disable=SC2086
    gh pr create --head "$branch" --base main --title "release v$target" \
        --body "Release v$target ($level) for #$1. Labels: $labels." $flags
    gh pr merge "$branch" --auto --merge
    echo "opened release PR for v$target"
}

publish() { # $1 = release PR number
    version=$(manifest_version < package.blood)
    tag="v$version"
    labels=$(level_labels "$(gh api "repos/$GITHUB_REPOSITORY/pulls/$1" --jq '.labels[].name' | tr '\n' ' ')")
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        echo "$tag already tagged"
    else
        bot_identity
        git tag -a "$tag" -m "$tag"
        git push -q origin "$tag"
        echo "released $tag"
    fi
    drip update-self
    out=$(drip --json propagate)
    echo "$out" | jq -r '.data[] | "\(.action) \(.repo) \(.url // .reason // "")"'
    for url in $(echo "$out" | jq -r '.data[] | select(.action == "opened") | .url'); do
        flags=""
        for l in $labels; do flags="$flags --add-label $l"; done
        # shellcheck disable=SC2086
        gh pr edit "$url" $flags >/dev/null
        echo "labelled $url: $labels"
    done
}

release() {
    git fetch -q --tags --force origin
    pr=$(merged_pr)
    [ -n "$pr" ] || { echo "direct push (no merged pull request): no release"; exit 0; }
    number=${pr%% *}
    ref=${pr#* }
    case "$ref" in
        "$RELEASE_PREFIX"*) publish "$number" ;;
        *) prepare "$number" ;;
    esac
}

case "${1:-}" in
    preflight) preflight ;;
    release) release ;;
    *) fail "usage: release.sh preflight|release" ;;
esac
