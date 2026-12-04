#!/usr/bin/env bash
#
# ClickUp status writer for the CI integration workflow
# (.github/workflows/clickup-integration.yaml). Moves one or more ClickUp tasks
# to a target status and/or posts a comment on them, checking every API call for
# a non-2xx response instead of letting a 401/404/400 pass silently green.
#
# Task ids are read from argv, or from stdin (whitespace separated) when argv is
# empty, so it composes directly with the id extraction in the workflow:
#
#   .github/scripts/clickup-set-status.sh 86akmbbgp 86akmbbj4
#   git log --format=%B -1 <sha> | <id extraction> | xargs .github/scripts/clickup-set-status.sh
#
# Required env:
#   CLICKUP_API_TOKEN      ClickUp API token. Without it the script runs only in
#                          DRY_RUN mode, where it reports the ids it was handed
#                          and exits without contacting the API.
#
# Optional env:
#   CLICKUP_TARGET_STATUS  Status to move each task to, e.g. "development".
#                          Empty means comment only, no status write.
#   CLICKUP_FORWARD_ONLY   "true" (default) skips the write when the task is
#                          already at or past the target in its own list's
#                          status order. That is what stops CI clobbering a task
#                          a human parked at `staging` / `ready to ship`, or
#                          reopening an `archived` / `Closed` one. "false" writes
#                          unconditionally — the `in review` write uses false,
#                          because reviewers rely on a follow-up PR pulling a
#                          task back to review. Ranks come from the list itself
#                          (GET /list/<id> .statuses[].orderindex), never from a
#                          hardcoded map, so a list with different statuses
#                          still compares correctly.
#   CLICKUP_REQUIRE_FROM   Only write when the task's CURRENT status is exactly
#                          this (case-insensitive). The manual reconciliation
#                          dispatch requires it, so a backfill can only advance
#                          tasks provably left where the bug put them and never
#                          one a human has since moved.
#   CLICKUP_ADD_ASSIGNEES  JSON array of ClickUp member ids to add on the same
#                          PUT, e.g. "[88043459]".
#   CLICKUP_COMMENT_TEXT   Plain-text comment to post on each task.
#   CLICKUP_COMMENT_JSON   Raw JSON body for the comment POST, for rich
#                          comments. Takes precedence over CLICKUP_COMMENT_TEXT.
#                          Callers must build it with `jq -n` — a PR title
#                          containing a quote breaks a hand-interpolated body.
#   CLICKUP_API_BASE       API root. Default https://api.clickup.com/api/v2.
#   DRY_RUN                "1" prints the decision for every task and makes no
#                          PUT or POST. This is how the workflow's behaviour is
#                          verified without writing to ClickUp.
#
# Outputs:
#   A decision line per task on stdout, and a `::error title=ClickUp::`
#   annotation per failure. Exits 1 if ANY task failed — but only after every id
#   has been processed, so one bad id does not strand the rest of a promote.
#   Exits 2 on a usage error.
#
# Rate limits: ClickUp allows 100 requests a minute per token on most plans, and
# a large promote makes up to three calls per id. Every call goes through api(),
# which retries an HTTP 429 in place: it waits until the response's
# X-RateLimit-Reset (a Unix timestamp in seconds) plus one second, or 4, 8, 16
# and 32s when that header is missing or unparseable, each wait clamped to
# 1-60s, for at most 5 attempts. One line per wait goes to stderr. A 429 on the
# last attempt is returned to the caller and annotated like any other failure.
# No other status is ever retried.
#
# Note: -e is intentionally NOT set. A 404 on one task id has to be recorded and
# stepped over rather than aborting the run, so exit codes are checked
# explicitly. No associative arrays either: the list cache is a single slot, so
# this still runs under the bash 3.2 that ships with macOS.
set -uo pipefail

API_BASE="${CLICKUP_API_BASE:-https://api.clickup.com/api/v2}"
TOKEN="${CLICKUP_API_TOKEN:-}"
TARGET_STATUS="${CLICKUP_TARGET_STATUS:-}"
FORWARD_ONLY="${CLICKUP_FORWARD_ONLY:-true}"
REQUIRE_FROM="${CLICKUP_REQUIRE_FROM:-}"
ADD_ASSIGNEES="${CLICKUP_ADD_ASSIGNEES:-}"
COMMENT_TEXT="${CLICKUP_COMMENT_TEXT:-}"
COMMENT_JSON="${CLICKUP_COMMENT_JSON:-}"
DRY_RUN="${DRY_RUN:-0}"

FAILURES=0
LIST_CACHE_ID=""
RATE_LIMIT_ATTEMPTS=5
RATE_LIMIT_MAX_WAIT=60

TMPDIR_RUN="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_RUN"' EXIT

RESP="$TMPDIR_RUN/resp.json"
ERRF="$TMPDIR_RUN/curl.err"
HDRF="$TMPDIR_RUN/curl.headers"
TASK_JSON="$TMPDIR_RUN/task.json"
LIST_JSON="$TMPDIR_RUN/list.json"

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# GitHub renders an annotation as a single line, so fold newlines and cap the
# length — an un-folded ClickUp error body swallows the rest of the message.
annotate() {
  printf '::error title=ClickUp::%s\n' "$(printf '%s' "$1" | tr '\n\r' '  ' | cut -c1-800)"
  FAILURES=$((FAILURES + 1))
}

# rate_limit_wait <attempt> -> seconds to wait before retrying a 429, read from
# the last response's headers in $HDRF. X-RateLimit-Reset is a Unix timestamp in
# seconds; header names are case-insensitive and lines end in CR, hence the
# tolower and the tr. With no usable header, back off 4/8/16/32s so the retries
# still span a full one-minute window. `10#` keeps a leading zero from being
# read as octal. Always within 1..RATE_LIMIT_MAX_WAIT.
rate_limit_wait() {
  local attempt="$1" reset delay
  reset=$(tr -d '\r' 2>/dev/null < "$HDRF" \
    | awk -F: 'tolower($1) == "x-ratelimit-reset" { v = $2; gsub(/[[:space:]]/, "", v) } END { print v }')
  case "$reset" in
    '' | *[!0-9]*) delay=$((2 << attempt)) ;;
    *) delay=$((10#$reset - $(date +%s) + 1)) ;;
  esac
  [ "$delay" -lt 1 ] && delay=1
  [ "$delay" -gt "$RATE_LIMIT_MAX_WAIT" ] && delay=$RATE_LIMIT_MAX_WAIT
  printf '%s' "$delay"
}

# api <outfile> <method> <path> [json-body] -> prints the HTTP status code.
# Deliberately NOT `curl --fail`: --fail throws the response body away, and the
# body is exactly what the annotation needs to be actionable. A 429 is retried
# here (see "Rate limits" above); every other status goes straight back.
api() {
  local outfile="$1" method="$2" path="$3" data="${4:-}" code attempt=1 delay
  while :; do
    : > "$HDRF"
    if [ -n "$data" ]; then
      code=$(curl -sS -X "$method" "${API_BASE}${path}" \
        -H "Authorization: ${TOKEN}" \
        -H "Content-Type: application/json" \
        -d "$data" \
        -D "$HDRF" -o "$outfile" -w '%{http_code}' 2>"$ERRF")
    else
      code=$(curl -sS -X "$method" "${API_BASE}${path}" \
        -H "Authorization: ${TOKEN}" \
        -D "$HDRF" -o "$outfile" -w '%{http_code}' 2>"$ERRF")
    fi
    # An empty code means curl never got a response at all (DNS, TLS, refused);
    # its stderr is the only diagnostic, so promote it into the body.
    if [ -z "$code" ]; then
      cat "$ERRF" > "$outfile" 2>/dev/null
      code="000"
    fi
    if [ "$code" != "429" ] || [ "$attempt" -ge "$RATE_LIMIT_ATTEMPTS" ]; then
      break
    fi
    delay=$(rate_limit_wait "$attempt")
    attempt=$((attempt + 1))
    # stderr: stdout is the status code this function returns.
    echo "rate limited on ${method} ${path}; waiting ${delay}s (attempt ${attempt}/${RATE_LIMIT_ATTEMPTS})" >&2
    sleep "$delay"
  done
  printf '%s' "$code"
}

is_2xx() { case "$1" in 2??) return 0 ;; *) return 1 ;; esac; }

# Fetch the task's list once and reuse it — a promote carrying fifteen ids from
# the same list would otherwise make thirty calls.
load_list() {
  local list_id="$1" code
  if [ "$list_id" = "$LIST_CACHE_ID" ]; then
    return 0
  fi
  code=$(api "$LIST_JSON" GET "/list/${list_id}")
  if ! is_2xx "$code"; then
    annotate "list ${list_id} GET ${code} $(head -c 400 "$LIST_JSON")"
    LIST_CACHE_ID=""
    return 1
  fi
  LIST_CACHE_ID="$list_id"
  return 0
}

# Rank of a status NAME within the list's own status order. Both the target and
# the task's current status are resolved this way, from one source of truth, so
# there is no int-vs-string coercion between two different payload shapes.
rank_of() {
  jq -r --arg s "$1" \
    '[.statuses[] | select((.status | ascii_downcase) == ($s | ascii_downcase)) | .orderindex][0] // empty' \
    < "$LIST_JSON"
}

write_status() {
  local task_id="$1" code current_status list_id target_rank current_rank body returned

  code=$(api "$TASK_JSON" GET "/task/${task_id}")
  if ! is_2xx "$code"; then
    annotate "${task_id} GET task ${code} $(head -c 400 "$TASK_JSON")"
    return 0
  fi

  current_status=$(jq -r '.status.status // empty' < "$TASK_JSON")
  list_id=$(jq -r '.list.id // empty' < "$TASK_JSON")
  if [ -z "$current_status" ] || [ -z "$list_id" ]; then
    annotate "${task_id} task payload has no .status.status / .list.id"
    return 0
  fi

  if [ -n "$REQUIRE_FROM" ] && [ "$(lower "$current_status")" != "$(lower "$REQUIRE_FROM")" ]; then
    echo "skip ${task_id}: is '${current_status}', reconciliation requires '${REQUIRE_FROM}'"
    return 0
  fi

  if ! load_list "$list_id"; then
    return 0
  fi

  target_rank=$(rank_of "$TARGET_STATUS")
  if [ -z "$target_rank" ]; then
    echo "skip ${task_id}: list ${list_id} has no status '${TARGET_STATUS}'"
    return 0
  fi

  current_rank=$(rank_of "$current_status")
  if [ -z "$current_rank" ]; then
    echo "skip ${task_id}: current status '${current_status}' is not in list ${list_id}"
    return 0
  fi

  if [ "$FORWARD_ONLY" = "true" ] && [ "$current_rank" -ge "$target_rank" ]; then
    echo "skip ${task_id}: already '${current_status}' (rank ${current_rank}), at or past '${TARGET_STATUS}' (rank ${target_rank})"
    return 0
  fi

  if [ -n "$ADD_ASSIGNEES" ]; then
    body=$(jq -nc --arg s "$TARGET_STATUS" --argjson a "$ADD_ASSIGNEES" '{status: $s, assignees: {add: $a}}')
    if [ -z "$body" ]; then
      annotate "${task_id} CLICKUP_ADD_ASSIGNEES is not a JSON array: ${ADD_ASSIGNEES}"
      return 0
    fi
  else
    body=$(jq -nc --arg s "$TARGET_STATUS" '{status: $s}')
  fi

  if [ "$DRY_RUN" = "1" ]; then
    echo "[dry-run] ${task_id}: '${current_status}' (rank ${current_rank}) -> '${TARGET_STATUS}' (rank ${target_rank}) — would PUT ${body}"
    return 0
  fi

  code=$(api "$RESP" PUT "/task/${task_id}" "$body")
  if ! is_2xx "$code"; then
    annotate "${task_id} PUT status '${TARGET_STATUS}' ${code} $(head -c 400 "$RESP")"
    return 0
  fi

  # A successful PUT echoes the whole task, so the write can be confirmed rather
  # than assumed — a 200 with an unchanged status is still a failure.
  returned=$(jq -r '.status.status // empty' < "$RESP")
  if [ "$(lower "$returned")" != "$(lower "$TARGET_STATUS")" ]; then
    annotate "${task_id} PUT returned status '${returned}', expected '${TARGET_STATUS}'"
    return 0
  fi

  echo "ok ${task_id}: '${current_status}' -> '${returned}'"
  return 0
}

post_comment() {
  local task_id="$1" body code

  if [ -n "$COMMENT_JSON" ]; then
    body="$COMMENT_JSON"
  else
    body=$(jq -nc --arg t "$COMMENT_TEXT" '{comment_text: $t}')
  fi

  if [ "$DRY_RUN" = "1" ]; then
    echo "[dry-run] ${task_id}: would POST comment ${body}"
    return 0
  fi

  code=$(api "$RESP" POST "/task/${task_id}/comment" "$body")
  if ! is_2xx "$code"; then
    annotate "${task_id} POST comment ${code} $(head -c 400 "$RESP")"
    return 0
  fi

  echo "ok ${task_id}: comment posted"
  return 0
}

# ── Inputs ───────────────────────────────────────────────────────────────────
if [ -z "$TARGET_STATUS" ] && [ -z "$COMMENT_TEXT" ] && [ -z "$COMMENT_JSON" ]; then
  echo "::error title=ClickUp::nothing to do — set CLICKUP_TARGET_STATUS and/or a comment"
  exit 2
fi

if [ "$#" -gt 0 ]; then
  RAW_IDS="$*"
else
  RAW_IDS="$(cat)"
fi
# shellcheck disable=SC2086  # word splitting is how the id list is parsed
TASK_IDS=$(printf '%s\n' $RAW_IDS | sort -u)

if [ -z "$TASK_IDS" ]; then
  echo "No ClickUp task ids given — nothing to update."
  exit 0
fi

if [ -z "$TOKEN" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    for TASK_ID in $TASK_IDS; do
      echo "[dry-run] ${TASK_ID} -> '${TARGET_STATUS:-<no status write>}' (gate not evaluated: no CLICKUP_API_TOKEN)"
    done
    exit 0
  fi
  echo "::error title=ClickUp::CLICKUP_API_TOKEN is not set"
  exit 1
fi

# ── Run ──────────────────────────────────────────────────────────────────────
for TASK_ID in $TASK_IDS; do
  if [ -n "$TARGET_STATUS" ]; then
    write_status "$TASK_ID"
  fi
  if [ -n "$COMMENT_TEXT" ] || [ -n "$COMMENT_JSON" ]; then
    post_comment "$TASK_ID"
  fi
done

if [ "$FAILURES" -gt 0 ]; then
  echo "${FAILURES} ClickUp update(s) failed."
  exit 1
fi
exit 0
