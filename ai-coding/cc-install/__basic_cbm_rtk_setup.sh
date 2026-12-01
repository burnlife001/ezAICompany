#!/usr/bin/env bash
set -euo pipefail

# __cbm_rtk_setup.sh - Install local Claude Code configuration into the user's profile.
# - Preserves existing content in the target settings.json.
# - Adds or overwrites only keys that are present in the local settings.json.
# - Fills the env section from json/settings.env.json (whitelist keys such as
#   ANTHROPIC_* are kept from the actual settings.json when present).
# - Pauses after execution so the user can review output.

# Colors (disabled when stdout is not a terminal).
if [[ -t 1 ]]; then
	GREEN='\033[0;32m'
	RED='\033[0;31m'
	YELLOW='\033[1;33m'
	CYAN='\033[0;36m'
	RESET='\033[0m'
else
	GREEN=''
	RED=''
	YELLOW=''
	CYAN=''
	RESET=''
fi

info() { printf "${CYAN}%s${RESET}\n" "$*"; }
ok()   { printf "${GREEN}%s${RESET}\n" "$*"; }
warn() { printf "${YELLOW}%s${RESET}\n" "$*" >&2; }
err()  { printf "${RED}%s${RESET}\n" "$*" >&2; }

info "==> mcp_setup.sh starting"

# Normalize Windows USERPROFILE to forward slashes.
CLAUDE_DIR="${USERPROFILE//\\//}/.claude"
CLAUDE_JSON="${USERPROFILE//\\//}/.claude.json"
LOCAL_BIN_DIR="${USERPROFILE//\\//}/.local/bin"

# Resolve paths relative to this script so it can be run from any directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JQ="$SCRIPT_DIR/apps/jq.exe"
LOCAL_SETTINGS="$SCRIPT_DIR/json/settings.hooks.json"
LOCAL_ENV="$SCRIPT_DIR/json/settings.env.json"
LOCAL_MCP="$SCRIPT_DIR/json/.mcp.json"
LOCAL_CLAUDE="$SCRIPT_DIR/json/.claude.json"
LOCAL_HOOKS="$SCRIPT_DIR/hooks"

info "Script dir: $SCRIPT_DIR"
info "Target dir: $CLAUDE_DIR"
info "Target .claude.json: $CLAUDE_JSON"
info "Target bin dir: $LOCAL_BIN_DIR"

# Ensure destination directories exist.
mkdir -p "$CLAUDE_DIR"
mkdir -p "$CLAUDE_DIR/hooks"

# Verify bundled jq is available.
if [[ ! -x "$JQ" ]]; then
	err "ERROR: $JQ not found or not executable."
	read -rp "Press Enter to exit..."
	exit 1
fi

# 1. Deep-merge local settings.json into ~/.claude/settings.json.
#    - Existing target object keys are preserved.
#    - Local object keys add or overwrite recursively.
#    - Under "hooks", hook arrays are merged by matcher so existing
#      hooks for other tools are not removed.
if [[ ! -f "$LOCAL_SETTINGS" ]]; then
	err "ERROR: $LOCAL_SETTINGS not found"
	read -rp "Press Enter to exit..."
	exit 1
fi

TARGET_SETTINGS="$CLAUDE_DIR/settings.json"
if [[ -f "$TARGET_SETTINGS" ]]; then
	info "Deep-merging $LOCAL_SETTINGS into $TARGET_SETTINGS"
	"$JQ" -s --tab '
		def merge_hooks_array($target; $local):
			($target // []) as $t |
			($local // []) as $l |
			reduce ($l[]?) as $lh ($t;
				if any(.[]?; .matcher == $lh.matcher) then
					map(if .matcher == $lh.matcher then $lh else . end)
				else
					. + [$lh]
				end
			);
		def deep_merge($a; $b; $parent_is_hooks):
			if ($a | type) == "object" and ($b | type) == "object" then
				reduce ((($a | keys // []) + ($b | keys // [])) | unique)[] as $k ({};
					.[$k] = deep_merge($a[$k]; $b[$k]; ($parent_is_hooks or $k == "hooks"))
				)
			elif $parent_is_hooks and ($a | type) == "array" and ($b | type) == "array" then
				merge_hooks_array($a; $b)
			elif $b == null then
				$a
			else
				$b
			end;
		deep_merge(.[0]; .[1]; false)
	' "$TARGET_SETTINGS" "$LOCAL_SETTINGS" > "$TARGET_SETTINGS.tmp"
	mv "$TARGET_SETTINGS.tmp" "$TARGET_SETTINGS"
else
	info "Creating $TARGET_SETTINGS from $LOCAL_SETTINGS"
	cp "$LOCAL_SETTINGS" "$TARGET_SETTINGS"
fi

# 1b. Fill the env section from json/settings.env.json (whole-object replace),
#     keeping whitelist keys (secrets / endpoint / model choices) from the
#     actual target settings.json when present; same semantics as
#     __clean-rebuild-claude-settings-json.sh step 4.
PRESERVED_ENV_KEYS=(
	ANTHROPIC_AUTH_TOKEN
	ANTHROPIC_DEFAULT_OPUS_MODEL
	ANTHROPIC_BASE_URL
	ANTHROPIC_DEFAULT_HAIKU_MODEL
	ANTHROPIC_DEFAULT_SONNET_MODEL
	ANTHROPIC_MODEL
)
if [[ -f "$LOCAL_ENV" ]]; then
	if ! "$JQ" -e 'has("env")' "$LOCAL_ENV" >/dev/null 2>&1; then
		err "ERROR: $LOCAL_ENV has no env field"
		read -rp "Press Enter to exit..."
		exit 1
	fi
	MISSING=()
	OVERLAY='{}'
	for k in "${PRESERVED_ENV_KEYS[@]}"; do
		if [[ -z "$("$JQ" -r --arg k "$k" '.env[$k] // ""' "$TARGET_SETTINGS" 2>/dev/null)" ]]; then
			MISSING+=("$k")
		fi
		OVERLAY="$("$JQ" -c --arg k "$k" --slurpfile actual "$TARGET_SETTINGS" --slurpfile envf "$LOCAL_ENV" \
			'. + {($k): ($actual[0].env[$k] // $envf[0].env[$k])}' <<<"$OVERLAY")"
	done
	if [[ ${#MISSING[@]} -gt 0 ]]; then
		warn "WARNING: $TARGET_SETTINGS missing preserved keys (env file placeholder used): ${MISSING[*]}"
	fi
	info "Filling env section from $LOCAL_ENV (preserve: ${PRESERVED_ENV_KEYS[*]})"
	TMP_SETTINGS="$("$JQ" -s --argjson overlay "$OVERLAY" \
		'.[0] + {env: (.[1].env + $overlay)}' "$TARGET_SETTINGS" "$LOCAL_ENV")"
	"$JQ" empty <<<"$TMP_SETTINGS" 2>/dev/null || {
		err "ERROR: merged settings.json is not valid JSON (target left untouched)"
		read -rp "Press Enter to exit..."
		exit 1
	}
	printf '%s\n' "$TMP_SETTINGS" > "$TARGET_SETTINGS"
	ok "env section filled ($( "$JQ" '.env | length' "$TARGET_SETTINGS" ) keys)"
else
	warn "WARNING: $LOCAL_ENV not found, skipping env fill"
fi

# 2. Copy .mcp.json.
if [[ -f "$LOCAL_MCP" ]]; then
	info "Copying $LOCAL_MCP -> $CLAUDE_DIR/.mcp.json"
	cp "$LOCAL_MCP" "$CLAUDE_DIR/.mcp.json"
else
	warn "WARNING: $LOCAL_MCP not found, skipping"
fi

# 3. Reset .claude.json from the local template, but merge live mcpServers
#    back in. The template may be older than the live file; a blind copy
#    would silently drop MCP servers registered since the template snapshot
#    (same hazard __clean-rebuild-claude-settings-json.sh step 2 guards).
if [[ ! -f "$LOCAL_CLAUDE" ]]; then
	err "ERROR: $LOCAL_CLAUDE not found"
	read -rp "Press Enter to exit..."
	exit 1
fi

if [[ -f "$CLAUDE_JSON" ]]; then
	info "Resetting $CLAUDE_JSON from $LOCAL_CLAUDE (keep live mcpServers)"
	BACKUP_SUFFIX=".bak.$(date +%Y%m%d_%H%M%S)"
	cp -p "$CLAUDE_JSON" "${CLAUDE_JSON}${BACKUP_SUFFIX}"
	ok "Backed up live file to ${CLAUDE_JSON}${BACKUP_SUFFIX}"
	if ! "$JQ" -s '.[0] * (.[1] | if has("mcpServers") then {mcpServers: .mcpServers} else {} end)' \
		"$LOCAL_CLAUDE" "${CLAUDE_JSON}${BACKUP_SUFFIX}" > "$CLAUDE_JSON.tmp"; then
		err "ERROR: failed to merge mcpServers into $CLAUDE_JSON (live file untouched)"
		rm -f "$CLAUDE_JSON.tmp"
		read -rp "Press Enter to exit..."
		exit 1
	fi
	mv "$CLAUDE_JSON.tmp" "$CLAUDE_JSON"
else
	info "Copying $LOCAL_CLAUDE -> $CLAUDE_JSON"
	cp "$LOCAL_CLAUDE" "$CLAUDE_JSON"
fi

# 4. Copy hooks directory (replace existing).
if [[ -d "$LOCAL_HOOKS" ]]; then
	info "Copying $LOCAL_HOOKS -> $CLAUDE_DIR/hooks"
	rm -rf "$CLAUDE_DIR/hooks"
	cp -r "$LOCAL_HOOKS" "$CLAUDE_DIR/hooks"
else
	warn "WARNING: $LOCAL_HOOKS not found, skipping"
fi

# 5. Create symlinks for .exe files in the script directory under local/bin.

symlink_exes_to() {
	local target_dir="$1"
	local exe link_name link_path
	mkdir -p "$target_dir"
	shopt -s nullglob
	local exe_files=("$SCRIPT_DIR/apps"/*.exe)
	shopt -u nullglob

	if [[ ${#exe_files[@]} -eq 0 ]]; then
		warn "No .exe files found in $SCRIPT_DIR/apps"
		return
	fi

	for exe in "${exe_files[@]}"; do
		[[ -f "$exe" ]] || continue
		link_name="$(basename "$exe")"
		link_path="$target_dir/$link_name"

		if [[ -e "$link_path" || -L "$link_path" ]]; then
			rm -f "$link_path"
		fi

		if command -v cygpath >/dev/null 2>&1 && command -v cmd >/dev/null 2>&1; then
			local target_win link_win
			target_win="$(cygpath -w "$exe")"
			link_win="$(cygpath -w "$link_path")"
			if cmd //c mklink "$link_win" "$target_win" >/dev/null 2>&1; then
				ok "Symlinked $link_name -> $exe in $target_dir"
			else
				warn "WARNING: failed to create symlink for $link_name in $target_dir"
			fi
		else
			if ln -s "$exe" "$link_path"; then
				ok "Symlinked $link_name -> $exe in $target_dir"
			else
				warn "WARNING: failed to create symlink for $link_name in $target_dir"
			fi
		fi
	done
}

symlink_exes_to "$LOCAL_BIN_DIR"

# 6. Initialize rtk global hook with auto-patch.
# Make sure the local bin directory (where rtk may have been symlinked)
# is on PATH for this session.
export PATH="$LOCAL_BIN_DIR:$PATH"
if command -v rtk >/dev/null 2>&1; then
	info "Initializing rtk (rtk init -g --auto-patch)"
	rtk init -g --auto-patch
	ok "rtk initialized"
else
	warn "WARNING: rtk not found in PATH; skipping rtk init"
fi

ok "==> mcp_setup.sh finished"

# Pause before exiting. In non-interactive environments the read may fail;
# use || true so the script still exits cleanly when run manually.
read -rp "Press Enter to continue..." || true
