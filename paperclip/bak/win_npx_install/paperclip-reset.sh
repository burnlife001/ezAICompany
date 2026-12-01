#!/usr/bin/env bash
# Paperclip data reset — wipes issues, history, inbox, run logs, prompt cache.
# Keeps: agents, companies, projects, environments, settings, secrets.
#
# Usage:
#   ./paperclip-reset.sh          # interactive confirmation
#   ./paperclip-reset.sh --yes    # no prompt
#
# Requires: Paperclip server running (embedded PG must be up).

set -euo pipefail

DATA_ROOT="${USERPROFILE:-$HOME}/.paperclip/instances/default"
APP_NODE_MODULES="/e/__work/__paperclip/app/node_modules"

# ---- Discover embedded-postgres port (dynamic, not fixed 54329) ----
PG_PIDS=$(tasklist 2>/dev/null | grep -i 'postgres\.exe' | awk '{print $2}' | tr -d '\r')
PG_PORT=""
for pid in $PG_PIDS; do
  port=$(netstat -ano 2>/dev/null | tr -d '\r' | awk -v p="$pid" '$NF == p && /LISTENING/ {split($2, a, ":"); print a[2]; exit}')
  if [[ -n "$port" ]]; then
    PG_PORT="$port"
    PG_PID="$pid"
    break
  fi
done

if [[ -z "$PG_PORT" ]]; then
  echo "ERROR: Cannot find embedded-postgres listening port. Is Paperclip running?" >&2
  exit 2
fi
echo "  PostgreSQL: port=$PG_PORT pid=$PG_PID"
PG_URL="postgresql://paperclip:paperclip@localhost:${PG_PORT}/paperclip"

YES=0
[[ "${1:-}" == "--yes" || "${1:-}" == "-y" ]] && YES=1

# ---- Confirm ----
if [[ $YES -eq 0 ]]; then
  echo "This will WIPE:"
  echo "  - All issues + 28 issue-related tables (comments, approvals, labels, ...)"
  echo "  - activity_log, agent_wakeup_requests, heartbeat_runs/events, agent_task_sessions"
  echo "  - documents + document_revisions (cascade)"
  echo "  - run-logs/*.ndjson files"
  echo "  - claude-prompt-cache/* files"
  echo ""
  echo "Keeps: agents, companies, projects, environments, settings, skills, memberships."
  echo ""
  read -p "Type 'yes' to proceed: " ans
  [[ "$ans" == "yes" ]] || { echo "Aborted."; exit 1; }
fi

# ---- Locate postgres-js module in local npm install ----
if [[ ! -d "$APP_NODE_MODULES/postgres" ]]; then
  echo "ERROR: postgres-js module not found at $APP_NODE_MODULES/postgres" >&2
  echo "Install dependencies with: cd /e/__work/__paperclip/app && npm install" >&2
  exit 2
fi
NODE_MODULES_DIR="$APP_NODE_MODULES"

# ---- SQL truncate ----
echo "[1/3] Truncating database tables..."
cd "$NODE_MODULES_DIR"
node -e "
const postgres = require('./postgres');
const sql = postgres('$PG_URL', { onnotice: () => {} });
(async () => {
  try {
    await sql.unsafe('TRUNCATE TABLE issues, activity_log, agent_wakeup_requests, heartbeat_runs, heartbeat_run_events, agent_task_sessions RESTART IDENTITY CASCADE');
    await sql.unsafe('TRUNCATE TABLE documents, document_revisions RESTART IDENTITY CASCADE');
    await sql\`UPDATE companies SET issue_counter = 0\`;
    const checks = ['issues','activity_log','agent_wakeup_requests','heartbeat_runs','heartbeat_run_events','agent_task_sessions','issue_comments','documents','document_revisions'];
    for (const t of checks) {
      const r = await sql.unsafe('SELECT COUNT(*) AS n FROM ' + t);
      console.log('  ' + t.padEnd(28) + ' = ' + r[0].n);
    }
    console.log('  companies.issue_counter      = 0 (reset)');
  } catch (e) {
    console.error('  ERROR:', e.message);
    process.exitCode = 3;
  } finally {
    await sql.end();
  }
})();
"
cd - >/dev/null

# ---- File cleanup ----
echo "[2/3] Deleting run-logs/*.ndjson..."
if [[ -d "$DATA_ROOT/data/run-logs" ]]; then
  before=$(find "$DATA_ROOT/data/run-logs" -name '*.ndjson' 2>/dev/null | wc -l)
  find "$DATA_ROOT/data/run-logs" -mindepth 1 -delete 2>/dev/null || true
  echo "  removed $before ndjson files"
else
  echo "  (no run-logs dir)"
fi

echo "[3/3] Deleting claude-prompt-cache/*..."
caches=$(find "$DATA_ROOT/companies" -type d -name claude-prompt-cache 2>/dev/null || true)
if [[ -n "$caches" ]]; then
  while IFS= read -r c; do
    find "$c" -mindepth 1 -delete 2>/dev/null || true
    echo "  cleared: $c"
  done <<< "$caches"
else
  echo "  (no claude-prompt-cache dirs)"
fi

echo ""
echo "Done. Refresh the UI to see empty state."
