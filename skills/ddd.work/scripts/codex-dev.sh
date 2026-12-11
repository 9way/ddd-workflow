#!/usr/bin/env bash
# codex-dev.sh — dispatch one /ddd.work line to Codex as Dev B.
#
# Usage: bash codex-dev.sh <worktree> <prompt-file> <report-file> [model[-effort]]
# Default model: gpt-6-sol-medium (Sol burns about a fifth of Astra credits).
#
# - Runs `codex exec` inside <worktree>, which must be a linked git worktree
#   (the primary checkout is refused so Dev B can never edit the coordinator's
#   tree).
# - Prepends `developer_instructions` from ddd-developer.toml so Codex works in
#   the ddd-developer role and follows its completion protocol.
# - Writes Codex's final message to <report-file>; an empty report fails.
# - No --sandbox by default (global rule 6 on macOS). Hosts that keep upstream
#   sandboxing (e.g. WSL) may set CODEX_DEV_SANDBOX=workspace-write.

set -uo pipefail

worktree="${1:?Usage: codex-dev.sh <worktree> <prompt-file> <report-file> [model]}"
prompt_file="${2:?Usage: codex-dev.sh <worktree> <prompt-file> <report-file> [model]}"
report_file="${3:?Usage: codex-dev.sh <worktree> <prompt-file> <report-file> [model]}"
model="${4:-gpt-6-sol-medium}"

die() { echo "CODEX_DEV_ERROR: $*" >&2; exit 1; }

# Effort suffix: `gpt-6-sol-medium` → base model plus `-c model_reasoning_effort=medium`.
effort_args=()
case "$model" in
  *-low|*-medium|*-high|*-xhigh|*-max|*-ultra)
    effort_args=(-c "model_reasoning_effort=${model##*-}")
    model="${model%-*}"
    ;;
esac

[[ -f "$prompt_file" ]] || die "prompt file not found: $prompt_file"
[[ -d "$worktree" ]] || die "worktree not found: $worktree"
command -v codex >/dev/null 2>&1 || die "cli not found: codex"

worktree="$(cd "$worktree" && pwd -P)"
toplevel="$(git -C "$worktree" rev-parse --show-toplevel 2>/dev/null)" \
  || die "not inside a git repository: $worktree"
toplevel="$(cd "$toplevel" && pwd -P)"
[[ "$toplevel" == "$worktree" ]] || die "pass the worktree root, not a subdirectory: $worktree"

git_dir="$(cd "$worktree" && cd "$(git rev-parse --git-dir)" && pwd -P)"
common_dir="$(cd "$worktree" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
[[ "$git_dir" != "$common_dir" ]] \
  || die "refusing the primary checkout; create a dedicated worktree first: $worktree"

xdg_cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
role_toml=""
for candidate in "$xdg_cfg/codex/agents/ddd-developer.toml" "$HOME/.codex/agents/ddd-developer.toml"; do
  if [[ -r "$candidate" ]]; then role_toml="$candidate"; break; fi
done

role=""
if [[ -n "$role_toml" ]]; then
  role="$(python3 -c '
import sys, tomllib
with open(sys.argv[1], "rb") as f:
    value = tomllib.load(f).get("developer_instructions", "")
sys.stdout.write(value if isinstance(value, str) else "")
' "$role_toml" 2>/dev/null)" || role=""
  # Python < 3.11 (e.g. Ubuntu 22.04) has no tomllib: fall back to the same
  # triple-quoted extractor the xreview codex adapter uses.
  if [[ -z "$role" ]]; then
    role="$(awk '
      BEGIN { in_block = 0 }
      in_block && /"""[[:space:]]*$/ { sub(/"""[[:space:]]*$/, ""); if ($0 != "") print; exit }
      in_block { print; next }
      /^[[:space:]]*developer_instructions[[:space:]]*=[[:space:]]*"""/ {
        sub(/^[^"]*"""/, "")
        if ($0 ~ /"""[[:space:]]*$/) { sub(/"""[[:space:]]*$/, ""); print; exit }
        in_block = 1; if ($0 != "") print; next
      }
    ' "$role_toml" 2>/dev/null)"
  fi
fi
if [[ -z "$role" ]]; then
  echo "CODEX_DEV_WARN: ddd-developer role not loaded (${role_toml:-no toml found}); sending task prompt only" >&2
fi

effective_prompt="$(mktemp /tmp/codex-dev-prompt-XXXXXX)"
trap 'rm -f "$effective_prompt"' EXIT
{
  if [[ -n "$role" ]]; then printf '%s\n\n---\n\n' "$role"; fi
  cat "$prompt_file"
} > "$effective_prompt"

: > "$report_file"
sandbox_args=()
if [[ -n "${CODEX_DEV_SANDBOX:-}" ]]; then sandbox_args=(--sandbox "$CODEX_DEV_SANDBOX"); fi

(cd "$worktree" && codex exec ${sandbox_args[@]+"${sandbox_args[@]}"} ${effort_args[@]+"${effort_args[@]}"} \
  --ephemeral --model "$model" -o "$report_file" - < "$effective_prompt")
rc=$?
if [[ $rc -ne 0 ]]; then
  die "codex exited with code $rc (model: $model)"
fi
if [[ ! -s "$report_file" ]] || ! grep -q '[^[:space:]]' "$report_file"; then
  die "codex exited successfully but produced an empty report (model: $model)"
fi
