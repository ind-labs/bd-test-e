#!/bin/sh
# Org release rule (not drip's): after a pull request merges into main and CI passes,
# tag the next version.
#
# - Only merges of a pull request release; direct pushes to main do not.
# - If the PR raised `version` in package.blood above the last tag, that commit is tagged.
# - Otherwise the merged PR's labels choose the bump: breaking/release -> major,
#   feature -> minor, revision or none -> patch (drip bump PRs carry no labels).
#   The bump is committed on top of the merge commit and only the tag is pushed, so the
#   protected main branch is never written by CI; the next release starts from the tag.
set -eu

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git fetch -q --tags --force

if git tag --points-at HEAD | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
    t=$(git tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
    echo "HEAD is already released as $t"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "tag=$t" >> "$GITHUB_OUTPUT"; fi
    exit 0
fi

# A release commit on top of HEAD (see below) already released this merge.
for t in $(git tag --list 'v[0-9]*.[0-9]*.[0-9]*'); do
    if [ "$(git rev-parse -q --verify "$t^{commit}^" 2>/dev/null)" = "$(git rev-parse HEAD)" ]; then
        # Re-run of an already released merge: continue from its tag.
        git checkout -q "$t"
        echo "HEAD is already released as $t"
        if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "tag=$t" >> "$GITHUB_OUTPUT"; fi
        exit 0
    fi
done

prs=$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" --jq 'length')
if [ "$prs" = "0" ]; then
    echo "direct push (no merged pull request): no release"; exit 0
fi
labels=$(gh api "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" --jq '.[0].labels[].name')

last=$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
last=${last#v}
[ -n "$last" ] || last=0.0.0
current=$(sed -n 's/^    version: "\([0-9][0-9.]*\)"$/\1/p' package.blood | head -n 1)

newest=$(printf '%s\n%s\n' "$last" "$current" | sort -V | tail -n 1)
if [ "$current" != "$last" ] && [ "$newest" = "$current" ]; then
    next=$current
    echo "package.blood already at $next"
else
    level=patch
    for l in $labels; do
        case "$l" in
            breaking|release) level=major ;;
            feature) [ "$level" = major ] || level=minor ;;
        esac
    done
    major=${last%%.*}; rest=${last#*.}; minor=${rest%%.*}; patch=${rest#*.}
    case "$level" in
        major) next="$((major + 1)).0.0" ;;
        minor) next="$major.$((minor + 1)).0" ;;
        patch) next="$major.$minor.$((patch + 1))" ;;
    esac
    echo "labels: ${labels:-none} -> $level bump $last -> $next"
    sed -i "s/^    version: \"[0-9][0-9.]*\"$/    version: \"$next\"/" package.blood
    git commit -q -am "release v$next"
fi

git tag -a "v$next" -m "v$next"
git push -q origin "v$next"
echo "released v$next"
if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "tag=v$next" >> "$GITHUB_OUTPUT"; fi
