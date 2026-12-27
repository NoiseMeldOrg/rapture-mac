#!/usr/bin/env bash
# Removes the links that install-claude-skill.sh made. Nothing else.
set -euo pipefail
removed=0

for place in "$HOME/.claude/skills/rapture" "$HOME/.agents/skills/rapture" "$HOME/.local/bin/rapture"; do
  [ -L "$place" ] || continue
  case "$(readlink "$place")" in
    *.app/Contents/Resources/examples/claude-code/skill/rapture|*.app/Contents/Resources/Scripts/rapture) rm "$place"; echo "Removed $place"; removed=1 ;;
  esac
done
if [ "$removed" = 1 ]; then
  echo "✓ The Rapture skill is gone. Your notes are untouched."
else
  echo "There was nothing to remove."
fi
