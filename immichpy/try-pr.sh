#!/usr/bin/env bash
# Show what upstream PR $1 changes in immichpy's generated client: generate it with the
# release immichpy pins, then with that release plus the PR, and diff the two.
# Template-only PRs reuse the pinned jar with `-t`; anything else builds a jar.
# Run it through `mise run patch:try <pr>`; IMMICHPY_DIR points at the immichpy checkout.
set -euo pipefail

PR=$1
FORK=timonrieger/openapi-generator
IMMICHPY=${IMMICHPY_DIR:-$HOME/code/projects/immichpy}
TEMPLATES=modules/openapi-generator/src/main/resources/python

ROOT=$(git rev-parse --show-toplevel)
source "$ROOT/immichpy/lib.sh"
WORKTREE=$ROOT/.worktrees/try-$PR
CLIENT=$(mktemp -d)/immichpy
DIFF=$ROOT/.worktrees/try-$PR.diff
KEEP_WORKTREE=
cleanup() {
  git -C "$IMMICHPY" worktree remove --force "$CLIENT" 2>/dev/null || true
  # On a conflict, keep the worktree so the conflict can be resolved there.
  [ -n "$KEEP_WORKTREE" ] || git -C "$ROOT" worktree remove --force "$WORKTREE" 2>/dev/null || true
}
trap cleanup EXIT

release=$(sed -n 's/^GENERATOR_RELEASE = "\(.*\)"$/\1/p' "$IMMICHPY/.mise/tasks/generate-client.py")
target=$(gh release view "$release" -R "$FORK" --json targetCommitish -q .targetCommitish)
git -C "$ROOT" fetch -q --no-prune origin "$target"
git -C "$ROOT" worktree remove --force "$WORKTREE" 2>/dev/null || true
git -C "$ROOT" worktree add -q --detach "$WORKTREE" "$target"

cd "$WORKTREE"
KEEP_WORKTREE=1
echo "applying #$PR in $WORKTREE"
apply_pr "$PR"
KEEP_WORKTREE=
if git diff --name-only "$target" HEAD | grep -qv "^$TEMPLATES/"; then
  echo "#$PR changes more than python templates: building the jar"
  build_jar
  override=(OPENAPI_GENERATOR_JAR="$WORKTREE/$JAR")
else
  echo "#$PR only changes python templates: using $release with -t"
  override=(OPENAPI_GENERATOR_TEMPLATE_DIR="$WORKTREE/$TEMPLATES")
fi

git -C "$IMMICHPY" worktree add -q --detach "$CLIENT" HEAD
cd "$CLIENT"
export IMMICH_OPENAPI_REF=$(tr -d '[:space:]' < IMMICH-VERSION)
./.mise/tasks/generate-client.py >/dev/null
git add -A
git commit -q --no-verify --allow-empty -m "baseline $release"
env "${override[@]}" ./.mise/tasks/generate-client.py >/dev/null
git add -A

git diff --cached > "$DIFF"
if [ -s "$DIFF" ]; then
  git diff --cached --stat
  echo "#$PR changes immichpy's generated client, full diff: $DIFF"
else
  echo "#$PR has no impact on immichpy"
fi
