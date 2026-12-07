#!/usr/bin/env bash
#
# Prints the ClickUp task ids found in stdin and in any --branch names: space
# separated, sorted, unique, no trailing newline. Prints nothing (and still
# exits 0) when there are none. Used by .github/workflows/clickup-integration.yaml
# and kept byte-identical in every odin-* repo that has that workflow.
#
#   git log --format=%B A..B | clickup-extract-ids.sh
#   printf '%s\n' "$PR_TITLE" | clickup-extract-ids.sh --branch "$HEAD_REF"
#
# Ids are matched by SHAPE, never by prefix: 7+ lowercase letters and digits,
# with at least one digit and at least one letter. A hardcoded `86` prefix is
# what broke this when ClickUp moved to `17tw8yv…` ids. The length floor and the
# digit rule reject words (`bot`, `deps`, `release`); the letter rule rejects
# date-shaped segments such as `bugfix/01282025-dev`.
#
# stdin (commit messages, PR titles): an id counts only inside a
# conventional-commit subject line, `type(scope)?[id]:`, and is taken from inside
# its brackets. The optional leading `*` is the bullet GitHub puts before each
# message it inlines into a squash body. An unanchored `\[...\]` would also match
# `[bot]`, `[Changelog]`, `[no-task]` and any sibling task a body merely
# mentions, and the status writer turns a wrong id into a red run or the wrong
# task moved. A merge commit's "Merge pull request #N from <owner>/<branch>"
# line also counts, through the branch rule below: with merge commits, that line
# is the only place the id of a PR without one in its title survives.
#
# --branch: only the segment right after the type, `<type>/<id>-<slug>`, so slug
# words like `migration` never match.
#
# Exits 2 on a usage error, otherwise 0: a grep that matches nothing exits 1,
# and callers run under `bash -eo pipefail`.
set -uo pipefail

SUBJECT_RE='^\*?[[:space:]]*[a-z]+(\([^)]*\))?\[[a-z0-9]{7,}\]:'
ID_RE='\[[a-z0-9]{7,}\]'
BRANCH_RE='^[a-z]+/[a-z0-9]{7,}-'
MERGE_RE='^Merge pull request #[0-9]+ from [^/ ]+/'

BRANCHES=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --branch)
      if [ "$#" -lt 2 ]; then
        echo "usage: $0 [--branch <name>]... < text" >&2
        exit 2
      fi
      BRANCHES="${BRANCHES}${2}"$'\n'
      shift 2
      ;;
    *)
      echo "usage: $0 [--branch <name>]... < text" >&2
      exit 2
      ;;
  esac
done

TEXT="$(cat)"

branch_ids() {
  grep -oE "$BRANCH_RE" | sed -E 's#^[a-z]+/##; s#-$##'
}

{
  printf '%s\n' "$TEXT" | grep -oE "$SUBJECT_RE" | grep -oE "$ID_RE" | tr -d '[]'
  printf '%s\n' "$TEXT" | grep -E "$MERGE_RE" | sed -E "s|${MERGE_RE}||" | branch_ids
  printf '%s' "$BRANCHES" | branch_ids
} | grep '[0-9]' | grep '[a-z]' | sort -u | tr '\n' ' ' | sed 's/ $//'

exit 0
