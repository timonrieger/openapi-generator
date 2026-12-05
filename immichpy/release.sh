#!/usr/bin/env bash
# Rebuild the `immichpy` branch on an upstream release tag, apply the open PRs from
# patches.txt, build the CLI jar and publish it as a release of this fork.
# Run it through `mise run release <tag> [--no-publish]`; see mise.toml for the routine.
set -euo pipefail

BASE_TAG=$1
PUBLISH=${2:-}
FORK=timonrieger/openapi-generator

cd "$(git rev-parse --show-toplevel)"
git config rerere.enabled true
[ -z "$(git status --porcelain)" ] || { echo "working tree not clean" >&2; exit 1; }

TOOLING=$(mktemp -d)
cp -R immichpy/. "$TOOLING"
cp mise.toml "$TOOLING/mise.toml"
source "$TOOLING/lib.sh"

git fetch -q --no-prune upstream tag "$BASE_TAG" --no-tags
git switch -q -C immichpy "$BASE_TAG"
mkdir -p immichpy && cp -R "$TOOLING"/. immichpy/
mv immichpy/mise.toml mise.toml
git add immichpy mise.toml
git commit -q -m "immichpy: release tooling"

applied=()
while read -r pr _ <&3; do
  [[ -z $pr || $pr == \#* ]] && continue
  merge_commit=$(gh pr view "$pr" -R "$UPSTREAM" --json mergeCommit -q '.mergeCommit.oid // ""' 2>/dev/null)
  if [[ -n $merge_commit ]] && [[ $(gh api "repos/$UPSTREAM/compare/$BASE_TAG...$merge_commit" -q .status) =~ ^(behind|identical)$ ]]; then
    echo "#$pr is part of $BASE_TAG, remove it from immichpy/patches.txt"
    continue
  fi
  apply_pr "$pr"
  applied+=("#$pr $APPLIED_TITLE")
done 3< "$TOOLING/patches.txt"

build_jar

n=1
while git ls-remote --exit-code --tags origin "immichpy-$BASE_TAG-$n" >/dev/null; do n=$((n + 1)); done
RELEASE_TAG="immichpy-$BASE_TAG-$n"
SHA256=$(shasum -a 256 "$JAR" | cut -d' ' -f1)
echo "built $JAR for $RELEASE_TAG (sha256 $SHA256)"
[[ $PUBLISH == --no-publish ]] && exit 0

git push -q --force origin immichpy
notes="openapi-generator $BASE_TAG with these open upstream PRs:"
for line in "${applied[@]}"; do notes+=$'\n'"- $line"; done
notes+=$'\n\n'"sha256: \`$SHA256\`"
gh release create "$RELEASE_TAG" "$JAR" -R "$FORK" --target "$(git rev-parse HEAD)" \
  --title "$RELEASE_TAG" --notes "$notes"
echo "published https://github.com/$FORK/releases/download/$RELEASE_TAG/openapi-generator-cli.jar"
