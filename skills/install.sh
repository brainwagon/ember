#!/bin/bash
# Link each skills/ember-* into ~/.claude/skills/ so Claude Code finds them.  Safe to run again: a link that
# already points here is left alone, a stale link is replaced, a real directory or file of that name is never
# touched (it is reported and skipped).  The links point into this checkout, so editing a skill here edits it there.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
DEST=${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}
mkdir -p "$DEST"
status=0
for dir in "$HERE"/ember-*/; do
  name=$(basename "$dir"); src=${dir%/}; dst=$DEST/$name
  if [ -L "$dst" ]; then
    if [ "$(readlink "$dst")" = "$src" ]; then echo "ok       $name"; continue; fi
    ln -sfn "$src" "$dst"; echo "relinked $name -> $src"
  elif [ -e "$dst" ]; then
    echo "SKIPPED  $dst exists and is not a link" >&2; status=1
  else
    ln -s "$src" "$dst"; echo "linked   $name -> $src"
  fi
done
exit $status
