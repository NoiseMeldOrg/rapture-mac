#!/usr/bin/env bash
# Gives Claude Code the "rapture" skill and the `rapture` command.
#
# Both are links into the app, so an app update updates them too:
#   ~/.claude/skills/rapture   the skill, for Claude Code in every folder
#   ~/.agents/skills/rapture   the same for other assistants, if you use that folder
#   ~/.local/bin/rapture       the command
#
# Something of your own under one of these names is never replaced.
# To change the skill, copy the folder to another name and edit the copy.

set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOURCES="$(dirname "$SCRIPTS")"
SKILL="$RESOURCES/examples/claude-code/skill/rapture"

case "$RESOURCES" in
  *.app/Contents/Resources) ;;
  *) echo "Run this from the app: Settings > Advanced > AI assistants." >&2; exit 1 ;;
esac
case "$RESOURCES" in
  /Volumes/Rapture*|*/AppTranslocation/*)
    echo "Move Rapture to your Applications folder first, then open it from there." >&2; exit 1 ;;
esac
[ -f "$SKILL/SKILL.md" ] || { echo "This copy of Rapture has no skill in it. Download it again." >&2; exit 1; }

# True when nothing is there, or a link that an earlier install made.
ours() {
  [ ! -e "$1" ] && [ ! -L "$1" ] && return 0
  [ -L "$1" ] || return 1
  case "$(readlink "$1")" in *.app/Contents/Resources/examples/claude-code/skill/rapture|*.app/Contents/Resources/Scripts/rapture) return 0 ;; *) return 1 ;; esac
}

PLACES=("$HOME/.claude/skills/rapture")
[ -d "$HOME/.agents/skills" ] && PLACES+=("$HOME/.agents/skills/rapture")
for place in "${PLACES[@]}"; do
  ours "$place" || { echo "There is already a skill of your own at $place. Rename it first." >&2; exit 1; }
done
for place in "${PLACES[@]}"; do
  mkdir -p "$(dirname "$place")"
  ln -sfn "$SKILL" "$place"
done

COMMAND="$HOME/.local/bin/rapture"
if ours "$COMMAND"; then
  mkdir -p "$HOME/.local/bin"
  ln -sfn "$SCRIPTS/rapture" "$COMMAND"
else
  echo "Note: $COMMAND is something of your own, so it stays. The skill still finds the command inside the app."
fi

echo "✓ Claude Code knows your Rapture notes now. Ask it: what came in from my phone this week?"
