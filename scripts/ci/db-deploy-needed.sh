#!/usr/bin/env bash
# Decide whether this push must deploy the DB. Compare with the commit last
# deployed successfully to the same environment, so a migration whose own push
# run failed or was skipped is still picked up by the next green push.
#
# Env (required): GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_REF_NAME, GITHUB_OUTPUT,
#   DEPLOY_ENVIRONMENT (production / staging), plus GH_TOKEN for `gh`. Run inside
#   a clone that has full history.
#
# Which records count as a baseline: only deployments written by this
# repository's GitHub Actions for this environment AND this branch. The
# `environment` filter of the deployments API is case-insensitive, so
# `production` also returns the Vercel integration's `Production` records
# (ref = a commit sha, created by vercel[bot]); those say nothing about the
# Supabase DB. Do not filter on the creator login: a human can be the actor.
# This relies on deploy-db being the only job that uses these environments.
#
# Writes `deploy=true|false` to $GITHUB_OUTPUT. Fails open: when the history is
# unknown the answer is `true` (production still needs approval). An API error
# exits non-zero without writing `deploy=`, so the run fails loudly instead of
# silently skipping a deploy.
set -euo pipefail

: "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}" "${GITHUB_REF_NAME:?}" \
  "${GITHUB_OUTPUT:?}" "${DEPLOY_ENVIRONMENT:?}"

MIGRATIONS_DIR="supabase/migrations"
DEPLOYMENTS_PER_PAGE=30

# Plain assignments, not `< <(...)`: set -e does not see a failing command
# inside process substitution, which would turn an API error into deploy=true.
# `ref` is an exact, server-side filter, so foreign records are dropped before
# pagination; the jq filter re-checks every field because `environment` folds case.
deployments=$(gh api \
  "repos/$GITHUB_REPOSITORY/deployments?environment=$DEPLOY_ENVIRONMENT&ref=$GITHUB_REF_NAME&per_page=$DEPLOYMENTS_PER_PAGE" \
  --jq '.[]
        | select(.environment == env.DEPLOY_ENVIRONMENT
                 and .ref == env.GITHUB_REF_NAME
                 and .performed_via_github_app.slug == "github-actions")
        | "\(.id) \(.sha)"')

# Deployments are newest first. A record counts only when its latest status is
# success: later statuses such as inactive or failure mean it is not a state to
# diff against, so keep looking at older records.
last_sha=""
while read -r id sha; do
  [ -n "$id" ] || continue
  state=$(gh api "repos/$GITHUB_REPOSITORY/deployments/$id/statuses?per_page=1" \
    --jq '.[0].state // ""')
  if [ "$state" = "success" ]; then
    last_sha=$sha
    break
  fi
done <<<"$deployments"

deploy=true # unknown history -> deploy
if [ -n "$last_sha" ] \
  && git cat-file -e "${last_sha}^{commit}" 2>/dev/null \
  && git diff --quiet "$last_sha" "$GITHUB_SHA" -- "$MIGRATIONS_DIR"; then
  deploy=false
fi

echo "last successful $DEPLOY_ENVIRONMENT deployment: ${last_sha:-none}; deploy=$deploy"
echo "deploy=$deploy" >>"$GITHUB_OUTPUT"
