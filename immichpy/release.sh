#!/usr/bin/env bash
# Rebuild the `immichpy` branch on an upstream release tag, apply the open PRs from
# patches.txt, build the CLI jar and publish it as a release of this fork.
# Run it through `mise run release <tag> [--no-publish]`; see mise.toml for the routine.
set -euo pipefail

BASE_TAG=$1
PUBLISH=${2:-}
FORK=timonrieger/openapi-generator
UPSTREAM=OpenAPITools/openapi-generator
JAR=modules/openapi-generator-cli/target/openapi-generator-cli.jar

cd "$(git rev-parse --show-toplevel)"
git config rerere.enabled true
[ -z "$(git status --porcelain)" ] || { echo "working tree not clean" >&2; exit 1; }

TOOLING=$(mktemp -d)
cp -R immichpy/. "$TOOLING"
cp mise.toml "$TOOLING/mise.toml"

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
  title=$(gh pr view "$pr" -R "$UPSTREAM" --json title -q .title 2>/dev/null)
  git fetch -q --no-prune upstream "pull/$pr/head:refs/immichpy/pr-$pr" --force
  # The clone may be shallow: ask GitHub for the fork point and fetch just that commit.
  base=$(gh api "repos/$UPSTREAM/compare/master...$(git rev-parse "refs/immichpy/pr-$pr")" -q .merge_base_commit.sha)
  git fetch -q --no-prune upstream "$base"
  # Only the generator sources end up in the jar; tests, samples and docs would just conflict.
  # Open PRs overlap each other; rerere replays conflict resolutions from earlier rebuilds.
  if ! git diff "$base" "refs/immichpy/pr-$pr" -- ':(glob)modules/*/src/main/**' | git apply --3way --index; then
    git rerere
    unresolved=$(git diff --name-only --diff-filter=U)
    if grep -l '^<<<<<<<' $unresolved 2>/dev/null; then
      echo "#$pr conflicts in the files above: resolve them, run 'git add <files> && git rerere', then re-run this script" >&2
      exit 1
    fi
    git add -A
  fi
  git commit -q -m "$title (#$pr)"
  applied+=("#$pr $title")
done 3< "$TOOLING/patches.txt"

# mvnw resolves symlinked `java` shims (e.g. mise) to the wrong home; point it at the real one.
JAVA_HOME=$(java -XshowSettings:properties -version 2>&1 | sed -n 's/^ *java.home = //p')
export JAVA_HOME
rm -f "$JAR"
./mvnw -B -q clean package -DskipTests -Dmaven.javadoc.skip=true -Djacoco.skip=true \
  -pl modules/openapi-generator-cli -am

n=1
while git ls-remote --exit-code --tags origin "immichpy-$BASE_TAG-$n" >/dev/null; do n=$((n + 1)); done
RELEASE_TAG="immichpy-$BASE_TAG-$n"
[ -f "$JAR" ]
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
