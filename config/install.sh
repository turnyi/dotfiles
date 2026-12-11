#!/usr/bin/env bash
set -e
PATTERN="$1"
DOTFILES_DIR=~/Projects/dotfiles
CONFIG_PATH="$DOTFILES_DIR/config/.config"
HOME_SOURCE="$DOTFILES_DIR/config/home"
CONFIG_DIR="$HOME/.config"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="${DOTFILES_PROFILE:-full}"

case "$PROFILE" in
full) DESKTOP=true PERSONAL=true ;;
server-personal) DESKTOP=false PERSONAL=true ;;
server-team) DESKTOP=false PERSONAL=false ;;
*)
  echo "unknown DOTFILES_PROFILE: $PROFILE (full | server-personal | server-team)" >&2
  exit 1
  ;;
esac

source "$SCRIPT_DIR/utils.sh"

echo "🔧 Starting dotfiles setup (profile: $PROFILE)..."

# process_path "$CONFIG_PATH" "$CONFIG_DIR" ".config"
process_path "$HOME_SOURCE" "$HOME" "HOME"

TPM="$HOME/.tmux/plugins/tpm/bin/install_plugins"
if [ -x "$TPM" ] && command -v tmux >/dev/null; then
  echo -e "\n🧩 Installing tmux plugins..."
  "$TPM" >/dev/null && echo "  ✅ tmux plugins installed"
fi

if ! $DESKTOP; then
  echo -e "\n🖥️  Linking terminal configs..."
  mkdir -p "$CONFIG_DIR"
  for entry in starship.toml nvim lazygit ccstatusline tmuxinator; do
    [ -e "$CONFIG_PATH/$entry" ] || continue
    ln -sfn "$CONFIG_PATH/$entry" "$CONFIG_DIR/$entry"
    echo "  ✅ ~/.config/$entry → config/.config/$entry"
  done
fi

# Link the Rex config. Only init.lua: ~/.config/rex also holds files Rex writes
# itself, so the directory can't be a symlink. Reload a running server with
# `rex config reload`.
if $DESKTOP; then
  echo -e "\n🦖 Linking Rex config..."
  mkdir -p "$CONFIG_DIR/rex"
  ln -sfn "$CONFIG_PATH/rex/init.lua" "$CONFIG_DIR/rex/init.lua"
  echo "  ✅ ~/.config/rex/init.lua → config/.config/rex/init.lua"
fi

# Link the global Claude Code instructions. Deliberately NOT under config/home:
# process_directories rm -rf's each target dir before stowing, which would wipe
# ~/.claude (settings.json, projects/, bookmarks.tsv) on every run.
if $PERSONAL; then
  echo -e "\n🧠 Linking Claude Code instructions..."
  mkdir -p "$HOME/.claude"
  ln -sfn "$SCRIPT_DIR/claude/CLAUDE.md" "$HOME/.claude/CLAUDE.md"
  echo "  ✅ ~/.claude/CLAUDE.md → config/claude/CLAUDE.md"

  # Link each skill individually — ~/.claude/skills also holds skills installed
  # by Claude itself (canvas, handoff), so the directory can't be a symlink.
  mkdir -p "$HOME/.claude/skills"
  for skill in "$SCRIPT_DIR"/claude/skills/*/; do
    [ -d "$skill" ] || continue
    name="$(basename "$skill")"
    ln -sfn "${skill%/}" "$HOME/.claude/skills/$name"
    echo "  ✅ ~/.claude/skills/$name → config/claude/skills/$name"
  done

  # Link OpenCode V2 config individually — ~/.config/opencode also holds runtime
  # files (service.json, node_modules), and intentionally omits AGENTS.md so
  # OpenCode keeps falling back to ~/.claude/CLAUDE.md.
  echo -e "\n⚡ Linking OpenCode config..."
  mkdir -p "$CONFIG_DIR/opencode"
  for entry in opencode.jsonc cli.json opencode-adapter.md themes plugins; do
    [ -e "$CONFIG_PATH/opencode/$entry" ] || continue
    ln -sfn "$CONFIG_PATH/opencode/$entry" "$CONFIG_DIR/opencode/$entry"
    echo "  ✅ ~/.config/opencode/$entry → config/.config/opencode/$entry"
  done
fi

# Register the custom Claude Code status line (★ bookmark marker + dir ·
# branch · model — see scripts/claude-statusline.sh, linked by the stow above)
echo -e "\n📊 Registering Claude Code status line..."
CLAUDE_SETTINGS="$HOME/.claude/settings.json"
mkdir -p "$HOME/.claude"
[ -s "$CLAUDE_SETTINGS" ] || echo '{}' >"$CLAUDE_SETTINGS"
tmp="$(mktemp)"
jq '.statusLine = {type: "command", command: "~/scripts/claude-statusline.sh"}' \
  "$CLAUDE_SETTINGS" >"$tmp" && mv "$tmp" "$CLAUDE_SETTINGS"
echo "  ✅ statusLine → ~/scripts/claude-statusline.sh"
ln -sfn "$HOME_SOURCE/scripts/claude-statusline-prefix.sh" "$HOME/.claude/statusline-prefix.sh"
echo "  ✅ ~/.claude/statusline-prefix.sh → scripts/claude-statusline-prefix.sh"

# Load each mod in every session. CLAUDE_CODE_PLUGIN_DIRS is read from the
# process env or this file's env block only, never from a project's settings.
echo -e "\n🧩 Registering Claude Code mods..."
mkdir -p "$HOME/.claude/mods"
mod_dirs=""
for mod in "$SCRIPT_DIR"/claude/mods/*/; do
  [ -d "$mod" ] || continue
  name="$(basename "$mod")"
  ln -sfn "${mod%/}" "$HOME/.claude/mods/$name"
  mod_dirs="${mod_dirs:+$mod_dirs:}$HOME/.claude/mods/$name"
  echo "  ✅ ~/.claude/mods/$name → config/claude/mods/$name"
done
tmp="$(mktemp)"
jq --arg dirs "$mod_dirs" '.env.CLAUDE_CODE_PLUGIN_DIRS = $dirs' \
  "$CLAUDE_SETTINGS" >"$tmp" && mv "$tmp" "$CLAUDE_SETTINGS"

# Report each agent's state onto its tmux pane (see scripts/claude-hook-state.sh).
# Registration filters our own command out of each event before re-adding it, so
# reruns stay idempotent without disturbing hooks owned by other projects.
echo -e "\n🚦 Registering Claude agent state hooks..."
tmp="$(mktemp)"
jq --arg cmd "~/scripts/claude-hook-state.sh" '
  def entry($matcher):
    (if $matcher == null then {} else {matcher: $matcher} end)
    + {hooks: [{type: "command", command: $cmd, timeout: 5, async: true}]};
  def register($event; $matcher):
    .hooks[$event] = (
      ((.hooks[$event] // []) | map(select([.hooks[].command] | index($cmd) | not)))
      + [entry($matcher)]
    );
  register("PreToolUse"; "*")
  | register("PostToolUse"; "TaskCreate")
  | register("Notification"; null)
  | register("Stop"; null)
  | register("UserPromptSubmit"; null)
  | register("SessionStart"; null)
  | register("SessionEnd"; null)
  | register("SubagentStart"; null)
  | register("SubagentStop"; null)
' "$CLAUDE_SETTINGS" >"$tmp" && mv "$tmp" "$CLAUDE_SETTINGS"
echo "  ✅ PreToolUse/Notification/Stop/UserPromptSubmit/Session*/Subagent* → ~/scripts/claude-hook-state.sh"

echo -e "\n🪐 Registering Antigravity agent state hooks..."
AGY_HOOKS="$HOME/.gemini/config/hooks.json"
mkdir -p "$HOME/.gemini/config"
[ -s "$AGY_HOOKS" ] || echo '{}' >"$AGY_HOOKS"
tmp="$(mktemp)"
jq --arg cmd "~/scripts/agy-hook-state.sh" '
  .["agent-state"] = {
    SessionStart: [{type: "command", command: ($cmd + " SessionStart"), timeout: 5}],
    PreToolUse: [{matcher: ".*", hooks: [{type: "command", command: ($cmd + " PreToolUse"), timeout: 5}]}],
    PostToolUse: [{matcher: "ask_question", hooks: [{type: "command", command: ($cmd + " PostToolUse"), timeout: 5}]}],
    Stop: [{type: "command", command: ($cmd + " Stop"), timeout: 5}]
  }
' "$AGY_HOOKS" >"$tmp" && mv "$tmp" "$AGY_HOOKS"
echo "  ✅ SessionStart/PreToolUse/PostToolUse/Stop → ~/scripts/agy-hook-state.sh"

# Start every session in bypassPermissions. skipDangerousModePermissionPrompt
# suppresses the confirmation dialog that mode otherwise shows on each startup.
if $PERSONAL; then
  echo -e "\n🔓 Setting default permission mode..."
  tmp="$(mktemp)"
  jq '.permissions.defaultMode = "bypassPermissions"
      | .skipDangerousModePermissionPrompt = true' \
    "$CLAUDE_SETTINGS" >"$tmp" && mv "$tmp" "$CLAUDE_SETTINGS"
  echo "  ✅ permissions.defaultMode → bypassPermissions"

  # Centinel sessions are shared between machines (centinel-v2 scripts/devbox/sync.sh),
  # so one machine's 30-day transcript cleanup would delete them everywhere.
  tmp="$(mktemp)"
  jq '.cleanupPeriodDays = 3650' "$CLAUDE_SETTINGS" >"$tmp" && mv "$tmp" "$CLAUDE_SETTINGS"
  echo "  ✅ cleanupPeriodDays → 3650"

  # Register the Linear MCP server. A single entry serves both workspaces: the
  # Authorization header is expanded from LINEAR_API_KEY at connect time, and
  # zsh/linear.zsh sets that per project directory. See that file for details.
  echo -e "\n📋 Registering Linear MCP server..."
  CLAUDE_JSON="$HOME/.claude.json"
  [ -s "$CLAUDE_JSON" ] || echo '{}' >"$CLAUDE_JSON"
  tmp="$(mktemp)"
  jq '.mcpServers.linear = {
        type: "http",
        url: "https://mcp.linear.app/mcp",
        headers: {Authorization: "Bearer ${LINEAR_API_KEY}"}
      }' "$CLAUDE_JSON" >"$tmp" && mv "$tmp" "$CLAUDE_JSON"
  echo "  ✅ mcpServers.linear → https://mcp.linear.app/mcp"

  # The API keys themselves are per-machine and live in the system keyring, not
  # in this repo. Warn rather than fail: the rest of the setup is still valid.
  if command -v secret-tool >/dev/null 2>&1; then
    for slot in centinel optitask; do
      if secret-tool lookup linear "$slot" >/dev/null 2>&1; then
        echo "  ✅ keyring: linear/$slot"
      else
        echo "  ⚠️  keyring: linear/$slot missing — run:"
        echo "      secret-tool store --label=\"Linear ${slot}\" linear $slot"
      fi
    done
  fi
fi

if ! $DESKTOP; then
  if $PERSONAL; then
    echo -e "\n📎 Setting up ClipCascade clipboard sync (headless)..."
    if bash "$HOME_SOURCE/scripts/clipcascade.sh" setup; then
      echo "  ✅ ClipCascade ready"
    else
      echo "  ⚠️  ClipCascade setup failed — rerun: ~/scripts/clipcascade.sh setup"
    fi
  fi
  echo -e "\n✅ Dotfiles setup completed ($PROFILE)."
  exit 0
fi

# Desktop profiles only: on the devbox itself ~/.local/bin/devbox is the box's
# own command, and this would overwrite it.
echo -e "\n📦 Installing the devbox command..."
DEVBOX_SETUP="$HOME/Projects/Centinel/centinel-v2/scripts/devbox/setup.sh"
if [ ! -f "$DEVBOX_SETUP" ]; then
  echo "  ⚠️  centinel-v2 is not cloned in ~/Projects/Centinel — clone it and rerun this script"
elif bash "$DEVBOX_SETUP" "${DEVBOX_NAME:-martin}"; then
  echo "  ✅ devbox → ${DEVBOX_NAME:-martin}"
else
  echo "  ⚠️  devbox setup failed — rerun: bash $DEVBOX_SETUP ${DEVBOX_NAME:-martin}"
fi

echo -e "\n🧹 Scheduling the daily disk cleanup..."
mkdir -p "$CONFIG_DIR/systemd/user"
for unit in disk-clean.service disk-clean.timer; do
  ln -sfn "$CONFIG_PATH/systemd/user/$unit" "$CONFIG_DIR/systemd/user/$unit"
done
if systemctl --user daemon-reload && systemctl --user enable --now disk-clean.timer; then
  echo "  ✅ disk-clean.timer → ~/scripts/disk-clean.sh daily at 04:30"
else
  echo "  ⚠️  disk-clean.timer not enabled — rerun: systemctl --user enable --now disk-clean.timer"
fi

# Clipboard sync between machines (see scripts/clipcascade.sh). It needs the
# tailnet and, off the server host, ssh to it — so warn rather than fail.
echo -e "\n📎 Setting up ClipCascade clipboard sync..."
if bash "$HOME_SOURCE/scripts/clipcascade.sh" setup; then
  echo "  ✅ ClipCascade ready"
else
  echo "  ⚠️  ClipCascade setup failed — rerun: ~/scripts/clipcascade.sh setup"
fi

# if grep -qi "arch" /etc/os-release; then
#   echo "🟢 Running on Arch Linux"
#   arch_install="$SCRIPT_DIR/install-arch.sh"
#   bash $arch_install
# fi
#
# echo -e "\n✅ Dotfiles setup completed successfully."
