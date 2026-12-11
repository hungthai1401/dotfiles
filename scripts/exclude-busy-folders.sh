#!/bin/bash
# Exclude folders that AI agents and package managers rewrite all day from
# Spotlight indexing and Time Machine backups, on any of my Macs.
#
# Spotlight re-imports every changed file, so a folder like ~/.claude that
# rewrites thousands of files a day keeps mds_stores busy and its index
# growing. Time Machine would copy the same churn into every backup.
# Idea from https://x.com/kenn/status/2130626071494312395
#
# Usage:
#   scripts/exclude-busy-folders.sh           add exclusions (asks for sudo)
#   scripts/exclude-busy-folders.sh --status  show current state, change nothing
#
# Run it as your own user, once per user account. Every folder is excluded
# by path, including ones a machine doesn't have yet, so a tool installed
# later is covered without a rerun. Running it again is safe.
#
# macOS guards both Time Machine's exclusion list and Spotlight's Privacy
# list with TCC, so the terminal running this needs Full Disk Access
# (System Settings > Privacy & Security > Full Disk Access), even under sudo.
# On Linux there is no Spotlight or Time Machine, so it does nothing.
#
# Risks
#   - Time Machine stops keeping these folders. What survives a lost or
#     wiped disk is only what mackup copies into the backup repo, and only
#     as of its last push. The note on each folder below says what that
#     leaves out.
#   - Spotlight, Finder search, Raycast/Alfred file search and mdfind stop
#     finding files in these folders.
#   - Apple doesn't document editing VolumeConfiguration.plist. A macOS
#     update or a rebuilt index can drop the list, and mds can overwrite an
#     edit it hasn't picked up. Rerun with --status after a major update.
#   - Full Disk Access lets every command in that terminal read Mail,
#     Messages, Safari and other apps' data. Turn it off again afterwards
#     if the terminal doesn't need it.
#   - Fixed-path exclusions outlive the folder: whatever later appears at
#     one of these paths is skipped too, on every machine this ran on.
#
# Undo, per folder:
#   sudo tmutil removeexclusion -p "$HOME/.claude"
#   System Settings > Spotlight > Search Privacy, select it, press "-"

set -euo pipefail

# Relative to $HOME. Each note says what Time Machine no longer keeps that
# the backup repo doesn't track either.
FOLDERS=(
  # From the post.
  # Already outside Time Machine by macOS default. Loses nothing.
  "Library/Caches"
  # pnpm's global binaries and store; reinstall with pnpm add -g.
  "Library/pnpm"
  # Claude desktop: claude_desktop_config.json, i.e. its MCP servers.
  "Library/Application Support/Claude"
  # Codex desktop app state.
  "Library/Application Support/Codex"
  # User settings are in the backup repo; loses local chat and composer
  # history and per-workspace state.
  "Library/Application Support/Cursor"
  # Nothing of it is in the backup repo: settings, keybindings, history.
  "Library/Application Support/Antigravity"
  # Settings, hooks and statusline are in the backup repo, CLAUDE.md and
  # skills live in ~/.agents. Loses session transcripts (claude --resume),
  # history.jsonl, file-history (rewind checkpoints), plans, todos, and
  # agents that aren't symlinks into ~/.agents.
  ".claude"
  # Only auth.json and AGENTS.md are in mackup, and the repo has neither
  # yet. Loses config.toml (models, MCP servers), sessions, memories.
  ".codex"
  # The backup repo keeps hooks; loses extensions, mcp.json and rules.
  # scripts/cursor_extensions.sh saves the extension list to iCloud.
  ".cursor"
  # No mackup entry. Loses settings.json, GEMINI.md, skills, agents, and
  # Antigravity CLI conversations.
  ".gemini"
  # No mackup entry. Loses Grok CLI settings and sessions.
  ".grok"
  # Other agents I use (see mackup/applications).
  # The backup repo keeps vault, databases, devops, mcp, ssh, prompt-lib
  # and project-management. Loses paseo.db (agents, chats, workspaces),
  # memory.sqlite, config.json, schedules, skills, rules, and
  # daemon-keypair.json, the daemon's identity for paired clients.
  ".paseo"
  # The backup repo keeps agent settings, models, MCP config, extensions
  # and themes. Loses sessions, AGENTS.md, skills, trust.json and
  # mcp-auth.json (MCP logins).
  ".pi"
  # mackup keeps settings, config, hooks, skills, mcp.json; loses sessions.
  ".factory"
  # mackup keeps auth.json; loses sessions and stored conversations.
  ".local/share/opencode"
  # mackup keeps secrets.json; loses threads and history.
  ".local/share/amp"
  # Package manager and tool caches.
  # Rebuildable, but some are large to fetch again (uv's Python packages,
  # model downloads), and a few tools keep real state here.
  ".cache"
  # npm's download cache and logs; global packages live under nvm.
  ".npm"
  # bun's download cache.
  ".bun/install/cache"
)

TM_PREFS="/Library/Preferences/com.apple.TimeMachine"
PLISTBUDDY="/usr/libexec/PlistBuddy"

if [[ $(uname -s) != Darwin ]]; then
  echo "Spotlight and Time Machine are macOS only; nothing to do on $(uname -s)."
  exit 0
fi

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your own user, not root; it calls sudo where needed." >&2
  exit 1
fi

pretty() {
  echo "~/${1#"$HOME"/}"
}

# APFS ignores letter case, but Time Machine and Spotlight compare paths
# exactly: an exclusion for ".../Antigravity" misses ".../antigravity". Use
# the name as it is on disk when the folder exists.
target() {
  /bin/realpath "$HOME/$1" 2>/dev/null || echo "$HOME/$1"
}

# Prints the strings of array $2 in plist $1, one per line. PlistBuddy prints
# "Array {", one entry per line, then "}".
plist_array() {
  "$PLISTBUDDY" -c "Print :$2" "$1" 2>/dev/null \
    | sed -e '1d' -e '$d' -e 's/^[[:space:]]*//'
}

# Catalina moved the store to the Data volume; older systems keep it at /.
# Without Full Disk Access even root can stat the file but not open it, and
# PlistBuddy then treats it as missing and would write a fresh plist over
# the real one. So only accept a file that root can open and parse.
spotlight_plist() {
  local p
  for p in /System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist \
           /.Spotlight-V100/VolumeConfiguration.plist; do
    if sudo plutil -lint -s "$p" >/dev/null 2>&1; then
      echo "$p"
      return
    fi
  done
}

# Fixed-path exclusions live in SkipPaths. Read them through cfprefsd, which
# may hold changes not yet written to the file.
tm_skip_paths() {
  local tmp
  tmp=$(mktemp)
  defaults export "$TM_PREFS" "$tmp" 2>/dev/null || true
  plist_array "$tmp" SkipPaths
  rm -f "$tmp"
}

indexed_count() {
  mdfind -onlyin "$1" 'kMDItemFSName == "*"' 2>/dev/null | wc -l | tr -d ' '
}

show_status() {
  local rel dir tm
  printf '%-48s %-13s %s\n' "FOLDER" "TIME MACHINE" "SPOTLIGHT FILES"
  for rel in "${FOLDERS[@]}"; do
    dir="$HOME/$rel"
    if [[ ! -d "$dir" ]]; then
      printf '%-48s %s\n' "$(pretty "$dir")" "-"
      continue
    fi
    tm=$(tmutil isexcluded "$dir" | grep -o 'Excluded\|Included' || echo '?')
    printf '%-48s %-13s %s\n' "$(pretty "$dir")" "$tm" "$(indexed_count "$dir")"
  done
  echo
  echo "\"-\" means the folder doesn't exist on this machine."
  echo "SPOTLIGHT FILES counts what the index still holds; it drops to 0"
  echo "within a few minutes of a folder joining the Privacy list."
}

exclude_from_time_machine() {
  local current rel dir
  current=$(tm_skip_paths)
  echo "Time Machine:"
  for rel in "${FOLDERS[@]}"; do
    dir=$(target "$rel")
    if grep -Fxq -- "$dir" <<<"$current"; then
      echo "  kept   $(pretty "$dir")"
    else
      # Fixed-path exclusion: applies whenever something exists at the path,
      # so it covers folders this machine doesn't have yet.
      sudo tmutil addexclusion -p "$dir"
      echo "  added  $(pretty "$dir")"
    fi
  done
}

exclude_from_spotlight() {
  local plist=$1 current rel dir changed=0
  if ! sudo "$PLISTBUDDY" -c "Print :Exclusions" "$plist" >/dev/null 2>&1; then
    sudo "$PLISTBUDDY" -c "Add :Exclusions array" "$plist"
  fi
  current=$(sudo "$PLISTBUDDY" -c "Print :Exclusions" "$plist" \
    | sed -e '1d' -e '$d' -e 's/^[[:space:]]*//')

  echo "Spotlight:"
  for rel in "${FOLDERS[@]}"; do
    dir=$(target "$rel")
    if grep -Fxq -- "$dir" <<<"$current"; then
      echo "  kept   $(pretty "$dir")"
    else
      sudo "$PLISTBUDDY" -c "Add :Exclusions: string $dir" "$plist"
      changed=1
      echo "  added  $(pretty "$dir")"
    fi
  done

  if [[ $changed -eq 1 ]]; then
    # mds reads the Privacy list at launch; launchd starts it again at once.
    sudo launchctl kickstart -k system/com.apple.metadata.mds 2>/dev/null \
      || sudo killall mds 2>/dev/null || true
    echo
    echo "Restarted Spotlight (mds). Check in a few minutes with: $0 --status"
  fi
}

apply() {
  sudo -v

  # Both tmutil addexclusion -p and the Spotlight plist need Full Disk
  # Access; check once before changing anything.
  local plist
  plist=$(spotlight_plist)
  if [[ -z $plist ]]; then
    echo "This terminal lacks Full Disk Access, which Time Machine and" >&2
    echo "Spotlight exclusions both need. Add it in System Settings >" >&2
    echo "Privacy & Security > Full Disk Access, restart it, and run again." >&2
    exit 1
  fi

  exclude_from_time_machine
  echo
  exclude_from_spotlight "$plist"
}

case "${1:-}" in
  --status) show_status ;;
  "") apply ;;
  *)
    echo "Usage: $0 [--status]" >&2
    exit 1
    ;;
esac
