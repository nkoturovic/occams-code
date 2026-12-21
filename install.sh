#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
DRY_RUN=false
COPY_MODE=false
MIGRATE_V1=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)    DRY_RUN=true ;;
    --copy)       COPY_MODE=true ;;
    --migrate-v1) MIGRATE_V1=true ;;
    -h|--help)
      echo "Usage: ./install.sh [--dry-run] [--copy] [--migrate-v1]"
      echo "  --dry-run     Print planned actions without writing files"
      echo "  --copy        Copy AGENTS.md, bin/oc, lib/, and commands instead of symlinking"
      echo "  --migrate-v1  Back up legacy v1 .json/lock files out of $TARGET_DIR"
      exit 0 ;;
    *) echo "error: unknown flag: $1" >&2; exit 2 ;;
  esac
  shift
done

command -v python3 >/dev/null || { echo "error: python3 is required" >&2; exit 1; }

run() {
  if $DRY_RUN; then echo "[dry-run] $*"; else "$@"; fi
}

link_or_copy() {
  local src="$1" dst="$2"
  run mkdir -p "$(dirname "$dst")"
  if $COPY_MODE; then
    run rm -f "$dst"
    run cp "$src" "$dst"
  else
    run ln -sfn "$src" "$dst"
  fi
}

LEGACY_FILES=(
  opencode.json oh-my-opencode-slim.json tui.json
  model-profile.jsonc package.json bun.lock package-lock.json
)

if $MIGRATE_V1; then
  BACKUP_DIR="$TARGET_DIR/.v1-backup-$(date +%Y%m%d-%H%M%S)"
  moved=false
  for f in "${LEGACY_FILES[@]}"; do
    if [[ -e "$TARGET_DIR/$f" || -L "$TARGET_DIR/$f" ]]; then
      $moved || { run mkdir -p "$BACKUP_DIR"; moved=true; }
      run mv "$TARGET_DIR/$f" "$BACKUP_DIR/$f"
    fi
  done
  if $moved; then
    if $DRY_RUN; then
      echo "(dry-run) [migrate] would move legacy v1 files to $BACKUP_DIR"
    else
      echo "[migrate] moved legacy v1 files to $BACKUP_DIR"
    fi
  fi
fi

run mkdir -p "$TARGET_DIR/bin" "$TARGET_DIR/lib" "$TARGET_DIR/commands" "$BIN_DIR"
link_or_copy "$REPO_DIR/AGENTS.md" "$TARGET_DIR/AGENTS.md"
link_or_copy "$REPO_DIR/bin/oc" "$TARGET_DIR/bin/oc"
link_or_copy "$REPO_DIR/lib/core.py" "$TARGET_DIR/lib/core.py"
link_or_copy "$REPO_DIR/lib/tui.py" "$TARGET_DIR/lib/tui.py"
for cmd in "$REPO_DIR"/commands/*.md; do
  link_or_copy "$cmd" "$TARGET_DIR/commands/$(basename "$cmd")"
done

for cfg in opencode.jsonc oh-my-opencode-slim.jsonc; do
  if [[ -e "$TARGET_DIR/$cfg" || -L "$TARGET_DIR/$cfg" ]]; then
    echo "[keep] $TARGET_DIR/$cfg already exists (leaving customizations intact)"
  else
    run cp "$REPO_DIR/config/$cfg" "$TARGET_DIR/$cfg"
  fi
done

run ln -sfn "$TARGET_DIR/bin/oc" "$BIN_DIR/oc"

for conflict in opencode.json oh-my-opencode-slim.json; do
  if [[ -e "$TARGET_DIR/$conflict" || -L "$TARGET_DIR/$conflict" ]] && ! $MIGRATE_V1; then
    echo "[warn] legacy $TARGET_DIR/$conflict exists; re-run with --migrate-v1 to archive it"
  fi
done

echo "Done. Next steps:"
echo "  opencode plugin add oh-my-opencode-slim@3.0.9   # warm plugin cache"
echo "  oc doctor && oc presets"
