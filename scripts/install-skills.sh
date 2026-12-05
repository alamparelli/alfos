#!/usr/bin/env bash
# Symlinks the Alfos Claude Code skills from this repo into the Claude skills
# directory, so Claude Code loads them and always reads the repo copy.
#
#   scripts/install-skills.sh               install or refresh the symlinks
#   scripts/install-skills.sh --uninstall   remove the symlinks that point here
#   scripts/install-skills.sh -h            show this help
#
# Target directory: $CLAUDE_SKILLS_DIR, defaulting to $HOME/.claude/skills.
# A real file or directory already in the way is moved to <name>.bak.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILLS_DIR="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
SKILLS=(alfos alfos-add-tool)

usage() {
  cat <<USAGE
Usage: scripts/install-skills.sh [--uninstall | -h | --help]

Symlink the Alfos skills (${SKILLS[*]}) from this repo into:
  ${SKILLS_DIR}

  (no flag)     install or refresh the symlinks
  --uninstall   remove the symlinks that point into this repo and restore
                <name>.bak when one exists
  -h, --help    show this help

Set CLAUDE_SKILLS_DIR to use another skills directory.
USAGE
}

install_one() {
  local name="$1"
  local src="$ROOT/skills/$name"
  local dst="$SKILLS_DIR/$name"
  local bak

  if [ -L "$dst" ]; then
    if [ "$(readlink "$dst")" = "$src" ]; then
      echo "already installed: $dst"
      return 0
    fi
    echo "replacing symlink $dst (was -> $(readlink "$dst"))"
    rm "$dst"
  elif [ -e "$dst" ]; then
    bak="$dst.bak"
    if [ -e "$bak" ] || [ -L "$bak" ]; then
      bak="$dst.bak.$(date +%Y%m%d-%H%M%S)"
    fi
    mv "$dst" "$bak"
    echo "backed up existing $dst to $bak"
  fi

  ln -s "$src" "$dst"
  echo "linked $dst -> $src"
}

uninstall_one() {
  local name="$1"
  local dst="$SKILLS_DIR/$name"
  local bak="$dst.bak"
  local dest

  if [ ! -L "$dst" ]; then
    echo "not a symlink, left alone: $dst"
    return 0
  fi

  dest="$(readlink "$dst")"
  case "$dest" in
    "$ROOT"/*) ;;
    *)
      echo "skipped $dst: points outside this repo ($dest)"
      return 0
      ;;
  esac

  rm "$dst"
  echo "removed $dst"

  if [ -e "$bak" ] || [ -L "$bak" ]; then
    mv "$bak" "$dst"
    echo "restored $dst from $bak"
  fi
}

main() {
  local arg="${1:-}"

  case "$arg" in
    -h|--help)
      usage
      exit 0
      ;;
    --uninstall)
      for name in "${SKILLS[@]}"; do
        uninstall_one "$name"
      done
      echo "Done. Claude Code picks up the change at the next session."
      exit 0
      ;;
    "")
      ;;
    *)
      echo "error: unknown option: $arg" >&2
      usage >&2
      exit 2
      ;;
  esac

  mkdir -p "$SKILLS_DIR"
  for name in "${SKILLS[@]}"; do
    install_one "$name"
  done

  echo "Installed ${#SKILLS[@]} skills from $ROOT/skills into $SKILLS_DIR."
  echo "Claude Code loads skills at session start: start a new session to pick them up."
}

main "$@"
