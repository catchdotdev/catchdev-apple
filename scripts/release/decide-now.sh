#!/usr/bin/env bash
# Runs decide.sh against main, the tags and CI's results as they are on GitHub now. The
# release workflow runs it in the job that decides, and again just before the tag is pushed,
# so a commit that passed CI while the tag was being built still stops an older one.
#
# Reads from the environment: GH_TOKEN (actions: read), GITHUB_REPOSITORY, RUNNER_TEMP,
# GITHUB_OUTPUT, GITHUB_STEP_SUMMARY, COMMIT, DRY_RUN and ALLOW_VERSION_JUMP ("true" or not), and
# TRIGGER_SHA (the commit whose green CI run started this one, if one did). Writes decide.sh's
# key=value lines to GITHUB_OUTPUT and its checks to the job summary; exits as decide.sh does.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

git fetch --quiet --force origin '+refs/heads/main:refs/remotes/origin/main' '+refs/tags/*:refs/tags/*'
gh api --method GET "repos/$GITHUB_REPOSITORY/actions/workflows/ci.yml/runs" \
  -f branch=main -f event=push -f status=success -F per_page=100 \
  --jq '.workflow_runs[].head_sha' > "$RUNNER_TEMP/green"
# The run that started this one passed, whether or not the list shows it yet.
if [ -n "${TRIGGER_SHA:-}" ]; then echo "$TRIGGER_SHA" >> "$RUNNER_TEMP/green"; fi

args=(--commit "$COMMIT" --main origin/main --green "$RUNNER_TEMP/green")
if [ "${DRY_RUN:-}" = true ]; then args+=(--dry-run); fi
if [ "${ALLOW_VERSION_JUMP:-}" = true ]; then args+=(--allow-version-jump); fi

status=0
"$here/decide.sh" "${args[@]}" > "$RUNNER_TEMP/decision" 2> "$RUNNER_TEMP/checks" || status=$?
cat "$RUNNER_TEMP/checks" "$RUNNER_TEMP/decision"
cat "$RUNNER_TEMP/decision" >> "$GITHUB_OUTPUT"

decision=$(sed -n 's/^decision=//p' "$RUNNER_TEMP/decision")
summary=$(sed -n 's/^summary=//p' "$RUNNER_TEMP/decision")
{
  echo "### ${summary:-decide.sh stopped without a decision: see the log}"
  if [ "${DRY_RUN:-}" = true ]; then echo; echo "A dry run: it tags nothing."; fi
  # A version that has its tag, the usual case, is the one line above.
  if [ "$decision" != skip ]; then echo; cat "$RUNNER_TEMP/checks"; fi
} >> "$GITHUB_STEP_SUMMARY"
if [ "$status" -ne 0 ]; then echo "::error title=Release::${summary:-decide.sh failed}"; fi
exit "$status"
