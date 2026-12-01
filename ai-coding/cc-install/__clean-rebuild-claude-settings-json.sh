#!/usr/bin/env bash
# __clean-claude-settings-json.sh
# Purpose: reset the bloated ~/.claude.json by overwriting it with the minimal
#          template json/.claude.json.
#          Additionally: fully reset ~/.claude/settings.json to
#            hooks + misc = json/settings.hooks.json + non-env top-level keys
#                           of json/settings.json.sample
#            env         = env from json/settings.env.json
#                          (verbatim, whole-object replace) EXCEPT the whitelist
#                          below, whose values are kept from the actual settings.json
#                          when present (otherwise the sample placeholder is used):
#                            ANTHROPIC_AUTH_TOKEN
#                            ANTHROPIC_DEFAULT_OPUS_MODEL
#                            ANTHROPIC_BASE_URL
#                            ANTHROPIC_DEFAULT_HAIKU_MODEL
#                            ANTHROPIC_DEFAULT_SONNET_MODEL
#                            ANTHROPIC_MODEL
#            plugins     = enabledPlugins / extraKnownMarketplaces / pluginConfigs
#                          preserved from the actual settings.json.
#          Any other accumulated top-level fields in settings.json are dropped.
#
# Flow:
#   1) backup ~/.claude.json
#   2) json/.claude.json + mcpServers(from backup, wins on conflict) → ~/.claude.json
#   3) backup ~/.claude/settings.json
#   4) settings.json = hooks-template + {env: sample.env, token from actual}
#
# Requires: jq (https://stedolan.github.io/jq/)
# Tested on: Windows 11 / git-bash, jq 1.8.1

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_JSON="$HOME/.claude.json"
CLAUDE_JSON_BASE="$SCRIPT_DIR/json/.claude.json"
SETTINGS_JSON="$HOME/.claude/settings.json"
SETTINGS_TEMPLATE="$SCRIPT_DIR/json/settings.hooks.json"
SETTINGS_SAMPLE="$SCRIPT_DIR/json/settings.json.sample"
SETTINGS_ENV="$SCRIPT_DIR/json/settings.env.json"
BACKUP_SUFFIX=".bak.$(date +%Y%m%d_%H%M%S)"

# Colors (disabled if not a TTY)
if [ -t 1 ]; then
  RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; NC=''
fi
log()   { echo -e "${GREEN}[$(date +%H:%M:%S)]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()   { echo -e "${RED}[ERR ]${NC} $*" >&2; }
die()   { err "$*"; exit 1; }

# ---- pre-checks -----------------------------------------------------------
[ -f "$CLAUDE_JSON" ]       || die "$CLAUDE_JSON not found"
[ -f "$CLAUDE_JSON_BASE" ]  || die "$CLAUDE_JSON_BASE not found"
[ -f "$SETTINGS_JSON" ]     || die "$SETTINGS_JSON not found"
[ -f "$SETTINGS_TEMPLATE" ] || die "$SETTINGS_TEMPLATE not found"
[ -f "$SETTINGS_SAMPLE" ]   || die "$SETTINGS_SAMPLE not found"
[ -f "$SETTINGS_ENV" ]      || die "$SETTINGS_ENV not found"
command -v jq >/dev/null 2>&1 || die "jq is required but not installed"

# validate JSON syntax before touching anything
jq empty "$CLAUDE_JSON"       2>/dev/null || die "$CLAUDE_JSON is not valid JSON"
jq empty "$CLAUDE_JSON_BASE"  2>/dev/null || die "$CLAUDE_JSON_BASE is not valid JSON"
jq empty "$SETTINGS_JSON"     2>/dev/null || die "$SETTINGS_JSON is not valid JSON"
jq empty "$SETTINGS_TEMPLATE" 2>/dev/null || die "$SETTINGS_TEMPLATE is not valid JSON"
jq empty "$SETTINGS_SAMPLE"   2>/dev/null || die "$SETTINGS_SAMPLE is not valid JSON"
jq empty "$SETTINGS_ENV"      2>/dev/null || die "$SETTINGS_ENV is not valid JSON"

# ---- step 1: backup -------------------------------------------------------
log "Step 1/4 — backup $CLAUDE_JSON"
cp -p "$CLAUDE_JSON" "${CLAUDE_JSON}${BACKUP_SUFFIX}"
log "        → ${CLAUDE_JSON}${BACKUP_SUFFIX}"

# ---- step 2: reset to template, but preserve live mcpServers ---------------
# The template may be older than the live file; mcpServers added since the
# template snapshot would be lost by a blind copy, so merge them back in.
log "Step 2/4 — reset $CLAUDE_JSON from $CLAUDE_JSON_BASE (keep live mcpServers)"
TMP_JSON="$(mktemp)"
jq -s '.[0] * (.[1] | if has("mcpServers") then {mcpServers: .mcpServers} else {} end)' \
  "$CLAUDE_JSON_BASE" "${CLAUDE_JSON}${BACKUP_SUFFIX}" > "$TMP_JSON"
jq empty "$TMP_JSON" 2>/dev/null || die "merged .claude.json is not valid JSON"
mv "$TMP_JSON" "$CLAUDE_JSON"

# ---- step 3: backup settings.json ------------------------------------------
log "Step 3/4 — backup $SETTINGS_JSON"
cp -p "$SETTINGS_JSON" "${SETTINGS_JSON}${BACKUP_SUFFIX}"
log "        → ${SETTINGS_JSON}${BACKUP_SUFFIX}"

# ---- step 4: full reset of settings.json ------------------------------------
# non-env = hooks template verbatim; env = settings.env.json verbatim, EXCEPT the
# whitelist PRESERVED_ENV_KEYS whose values are kept from the actual
# settings.json when present (otherwise the env file placeholder is used).
PRESERVED_ENV_KEYS=(
  ANTHROPIC_AUTH_TOKEN
  ANTHROPIC_DEFAULT_OPUS_MODEL
  ANTHROPIC_BASE_URL
  ANTHROPIC_DEFAULT_HAIKU_MODEL
  ANTHROPIC_DEFAULT_SONNET_MODEL
  ANTHROPIC_MODEL
)
if jq -e 'has("env")' "$SETTINGS_ENV" >/dev/null 2>&1; then
  # detect any preserved key whose actual value is missing; warn only.
  MISSING=()
  for k in "${PRESERVED_ENV_KEYS[@]}"; do
    if [ -z "$(jq -r --arg k "$k" '.env[$k] // ""' "$SETTINGS_JSON")" ]; then
      MISSING+=("$k")
    fi
  done
  if [ "${#MISSING[@]}" -gt 0 ]; then
    warn "Step 4/4 — actual $SETTINGS_JSON missing preserved keys (env file placeholder used): ${MISSING[*]}"
  fi
  log "Step 4/4 — reset settings.json: hooks from $SETTINGS_TEMPLATE, env from $SETTINGS_ENV (preserve: ${PRESERVED_ENV_KEYS[*]})"
  # build the jq "overlay" object — one entry per preserved key, falling back to env file.
  OVERLAY='{}'
  for k in "${PRESERVED_ENV_KEYS[@]}"; do
    OVERLAY="$(jq -c --arg k "$k" --slurpfile actual "$SETTINGS_JSON" --slurpfile envf "$SETTINGS_ENV" \
        '. + {($k): ($actual[0].env[$k] // $envf[0].env[$k])}' <<<"$OVERLAY")"
  done
  TMP="$(mktemp)"
  jq -s --argjson overlay "$OVERLAY" '
    .[0] as $actual | .[1] as $tpl | .[2] as $sample | .[3] as $envf
    | ($tpl | del(.env))
      + ($sample | del(.env))
      + {env: ($envf.env + $overlay)}
      # preserve live plugin state over the (possibly stale) sample
      + ($actual | {enabledPlugins, extraKnownMarketplaces, pluginConfigs}
                  | with_entries(select(.value != null)))
  ' "$SETTINGS_JSON" "$SETTINGS_TEMPLATE" "$SETTINGS_SAMPLE" "$SETTINGS_ENV" > "$TMP"
  jq empty "$TMP" 2>/dev/null || die "merged settings.json is not valid JSON"
  mv "$TMP" "$SETTINGS_JSON"
else
  die "$SETTINGS_ENV has no env field, aborting (settings.json left untouched)"
fi

# ---- verify ---------------------------------------------------------------
log "verify — final $CLAUDE_JSON:"
jq . "$CLAUDE_JSON"
log "verify — final $SETTINGS_JSON (top-level keys):"
jq 'keys' "$SETTINGS_JSON"
PRESERVE_STATUS="OK"
for k in "${PRESERVED_ENV_KEYS[@]}"; do
  CUR="$(jq -r --arg k "$k" '.env[$k] // ""' "$SETTINGS_JSON")"
  ACT="$(jq -r --arg k "$k" '.env[$k] // ""' "${SETTINGS_JSON}${BACKUP_SUFFIX}")"
  SAMPLE_VAL="$(jq -r --arg k "$k" '.env[$k] // ""' "$SETTINGS_ENV")"
  # pass when current == actual (preserved) OR current == sample (key not present in actual).
  if [ "$CUR" != "$ACT" ] && { [ -n "$ACT" ] || [ "$CUR" != "$SAMPLE_VAL" ]; }; then
    PRESERVE_STATUS="BROKEN($k)"
    break
  fi
done
log "verify — env key count: $(jq '.env | length' "$SETTINGS_JSON"), preserved-keys check: $PRESERVE_STATUS"
