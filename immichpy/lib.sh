# Shared by release.sh and try-pr.sh; source it, run from the repo root.

UPSTREAM=OpenAPITools/openapi-generator
JAR=modules/openapi-generator-cli/target/openapi-generator-cli.jar

# Apply the generator sources of upstream PR $1 to HEAD and commit them.
apply_pr() {
  local pr=$1 title base unresolved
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
  APPLIED_TITLE=$title
}

build_jar() {
  # mvnw resolves symlinked `java` shims (e.g. mise) to the wrong home; point it at the real one.
  JAVA_HOME=$(java -XshowSettings:properties -version 2>&1 | sed -n 's/^ *java.home = //p')
  export JAVA_HOME
  rm -f "$JAR"
  ./mvnw -B -q clean package -DskipTests -Dmaven.javadoc.skip=true -Djacoco.skip=true \
    -pl modules/openapi-generator-cli -am
  [ -f "$JAR" ]
}
