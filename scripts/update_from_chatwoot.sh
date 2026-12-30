#!/usr/bin/env bash
# Bring an official Chatwoot release into LakcheLink.
#
#   scripts/update_from_chatwoot.sh            latest stable release
#   scripts/update_from_chatwoot.sh v4.22.0    a specific release
#
# It prepares a local branch. It never pushes, deploys or touches lakchelink-main.
# Merge the pull request with "Create a merge commit". Squash or rebase drops the
# link to Chatwoot's history, and every later update would conflict from scratch.
set -euo pipefail

BASE=origin/lakchelink-main
cd "$(git rev-parse --show-toplevel)"

if [ -n "$(git status --porcelain)" ]; then
  echo "Commit or set aside your local changes first." >&2
  exit 1
fi

git remote get-url upstream >/dev/null 2>&1 ||
  git remote add upstream https://github.com/chatwoot/chatwoot.git

tag=${1:-$(git ls-remote --tags --refs --sort=-v:refname upstream 'v*' |
  sed 's#.*refs/tags/##' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sed -n 1p)}

git fetch origin lakchelink-main
git fetch --no-tags upstream "refs/tags/$tag:refs/tags/$tag"

if git merge-base --is-ancestor "$tag^{commit}" "$BASE"; then
  echo "LakcheLink already includes Chatwoot $tag."
  exit 0
fi

branch="chore/upgrade-chatwoot-${tag#v}"
git switch --no-track -c "$branch" "$BASE"

if ! git merge --no-ff -m "chore: upgrade Chatwoot to ${tag#v}" "$tag"; then
  echo
  echo "Resolve these files, then run: git add -A && git commit --no-edit"
  git diff --name-only --diff-filter=U
  exit 1
fi

echo "Chatwoot $tag merged into $branch. Push it and open a pull request into lakchelink-main."
