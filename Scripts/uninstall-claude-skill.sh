#!/usr/bin/env bash
# Removes the links that install-claude-skill.sh made. Nothing else.
set -euo pipefail

for place in "$HOME/.claude/skills/rapture" "$HOME/.agents/skills/rapture" "$HOME/.local/bin/rapture"; do
  [ -L "$place" ] || continue
  case "$(readlink "$place")" in
    */Rapture.app/Contents/Resources/*) rm "$place"; echo "Removed $place" ;;
  esac
done
echo "✓ The Rapture skill is gone. Your notes are untouched."
