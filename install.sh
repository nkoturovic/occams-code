#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
OPENCODE_DIR="${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
OCTET_DIR="$HOME/.octet"
OCT_DIR="${OCT_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/occams-octet}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
[[ "$BIN_DIR" != "/" ]] && BIN_DIR="${BIN_DIR%/}"

DRY_RUN=false
MIGRATE_V1=false
INSTALL_OC=false
INSTALL_OCT=false
EXPLICIT_TARGET=false

usage() {
  cat <<EOF
Usage: ./install.sh [oc|--oc] [oct|--oct] [--dry-run] [--migrate-v1]
  oc, --oc      Install OpenCode launcher (oc), AGENTS.md symlink, and starter configs
  oct, --oct    Install Octet launcher (oct) and starter configs
  --dry-run     Print planned actions without writing files
  --migrate-v1  Back up legacy OpenCode v1 .json/lock files out of $OPENCODE_DIR

With no target specified, installs each launcher whose harness CLI (opencode, octet)
is found on PATH. Shared slash commands/prompts and ~/.octet/AGENTS.md are wired by
occams-agentic (bootstrap.sh --update).
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    oc|--oc)      INSTALL_OC=true; EXPLICIT_TARGET=true ;;
    oct|--oct)    INSTALL_OCT=true; EXPLICIT_TARGET=true ;;
    --dry-run)    DRY_RUN=true ;;
    --migrate-v1) MIGRATE_V1=true ;;
    -h|--help)    usage; exit 0 ;;
    *)            echo "error: unknown flag or target: $1" >&2; exit 2 ;;
  esac
  shift
done

command -v python3 >/dev/null || { echo "error: python3 is required" >&2; exit 1; }
python3 -B -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' || {
  echo "error: python3 >= 3.10 is required" >&2
  exit 1
}

if ! $EXPLICIT_TARGET; then
  command -v opencode >/dev/null 2>&1 && INSTALL_OC=true
  command -v octet >/dev/null 2>&1 && INSTALL_OCT=true
  if ! $INSTALL_OC && ! $INSTALL_OCT; then
    echo "error: neither opencode nor octet was found on PATH." >&2
    echo "Install OpenCode or Octet, or specify targets explicitly: ./install.sh oc | ./install.sh oct" >&2
    exit 1
  fi
fi

if $MIGRATE_V1 && ! $INSTALL_OC; then
  echo "error: --migrate-v1 applies to OpenCode (oc) only" >&2
  exit 2
fi

run() {
  if $DRY_RUN; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

link_file() {
  local src="$1" dst="$2" src_dir dst_dir src_b="${1%/}" dst_b="${2%/}"
  src_b="${src_b##*/}"
  dst_b="${dst_b##*/}"
  src_dir="$(CDPATH='' cd -P -- "$(dirname -- "$src")" && pwd -P)"
  dst_dir="$(CDPATH='' cd -P -- "$(dirname -- "$dst")" 2>/dev/null && pwd -P || true)"
  if [[ -n "$dst_dir" && "$src_dir/$src_b" == "$dst_dir/$dst_b" ]]; then
    return 0
  fi
  if [[ ! -L "$dst" && -d "$dst" ]]; then
    echo "error: $dst is a directory; refusing to overwrite" >&2
    return 1
  fi
  if [[ -L "$dst" ]]; then
    run ln -sfn -- "$src" "$dst"
    return 0
  fi
  if [[ -e "$dst" ]]; then
    if [[ ! -f "$dst" ]]; then
      echo "error: $dst is not a regular file or symlink; refusing to overwrite" >&2
      return 1
    fi
    if command -v cmp >/dev/null 2>&1 && cmp -s -- "$src" "$dst"; then
      run ln -sfn -- "$src" "$dst"
      return 0
    fi
    local ts bak n=1
    ts="$(date +%Y%m%d-%H%M%S)"
    bak="$dst.bak.$ts"
    while [[ -e "$bak" || -L "$bak" ]]; do
      bak="$dst.bak.$ts.$n"
      n=$((n + 1))
    done
    run mv -- "$dst" "$bak"
    if $DRY_RUN; then
      echo "(dry-run) [backup] would move differing file $dst -> $bak"
    else
      echo "[backup] moved differing file $dst -> $bak"
    fi
  fi
  run ln -sfn -- "$src" "$dst"
}

copy_starter() {
  local src="$1" dst="$2"
  if [[ ! -L "$dst" && -d "$dst" ]]; then
    echo "error: $dst is a directory (expected a config file)" >&2
    return 1
  elif [[ ! -L "$dst" && -e "$dst" && ! -f "$dst" ]]; then
    echo "error: $dst is not a regular file (expected a config file)" >&2
    return 1
  elif [[ -e "$dst" || -L "$dst" ]]; then
    echo "[keep] $dst already exists (leaving customizations intact)"
  else
    run cp -- "$src" "$dst"
  fi
}

install_oc() {
  local legacy_files=(
    opencode.json oh-my-opencode-slim.json tui.json
    model-profile.jsonc package.json bun.lock package-lock.json
  )
  local f cfg conflict
  if $MIGRATE_V1; then
    local ts backup_dir n=1 moved=false
    ts="$(date +%Y%m%d-%H%M%S)"
    backup_dir="$OPENCODE_DIR/.v1-backup-$ts"
    while [[ -e "$backup_dir" || -L "$backup_dir" ]]; do
      backup_dir="$OPENCODE_DIR/.v1-backup-$ts.$n"
      n=$((n + 1))
    done
    for f in "${legacy_files[@]}"; do
      if [[ -e "$OPENCODE_DIR/$f" || -L "$OPENCODE_DIR/$f" ]]; then
        $moved || { run mkdir -p -- "$backup_dir"; moved=true; }
        run mv -- "$OPENCODE_DIR/$f" "$backup_dir/$f"
      fi
    done
    if $moved; then
      if $DRY_RUN; then
        echo "(dry-run) [migrate] would move legacy v1 files to $backup_dir"
      else
        echo "[migrate] moved legacy v1 files to $backup_dir"
      fi
    fi
  fi

  run mkdir -p -- "$OPENCODE_DIR" "$BIN_DIR"
  [[ -x "$REPO_DIR/bin/oc" ]] || run chmod +x -- "$REPO_DIR/bin/oc"
  link_file "$REPO_DIR/config/opencode/AGENTS.md" "$OPENCODE_DIR/AGENTS.md"
  link_file "$REPO_DIR/bin/oc" "$BIN_DIR/oc"

  for cfg in opencode.jsonc oh-my-opencode-slim.jsonc; do
    copy_starter "$REPO_DIR/config/opencode/$cfg" "$OPENCODE_DIR/$cfg"
  done

  for conflict in opencode.json oh-my-opencode-slim.json; do
    if [[ -e "$OPENCODE_DIR/$conflict" || -L "$OPENCODE_DIR/$conflict" ]] && ! $MIGRATE_V1; then
      echo "[warn] legacy $OPENCODE_DIR/$conflict exists; re-run with --migrate-v1 to archive it"
    fi
  done
}

install_oct() {
  local f
  run mkdir -p -- "$OCTET_DIR" "$OCT_DIR" "$BIN_DIR"

  if [[ ! -L "$OCTET_DIR/config.toml" && -d "$OCTET_DIR/config.toml" ]]; then
    echo "error: $OCTET_DIR/config.toml is a directory (expected a regular file)" >&2
    return 1
  elif [[ ! -L "$OCTET_DIR/config.toml" && -e "$OCTET_DIR/config.toml" && ! -f "$OCTET_DIR/config.toml" ]]; then
    echo "error: $OCTET_DIR/config.toml is not a regular file (expected a regular file)" >&2
    return 1
  elif [[ -L "$OCTET_DIR/config.toml" ]]; then
    echo "[warn] $OCTET_DIR/config.toml is a symlink (Octet requires a regular file; replace it manually before launching)" >&2
  elif [[ -e "$OCTET_DIR/config.toml" ]]; then
    echo "[keep] $OCTET_DIR/config.toml already exists (leaving customizations intact)"
  else
    run cp -- "$REPO_DIR/config/octet/config.toml" "$OCTET_DIR/config.toml"
  fi

  copy_starter "$REPO_DIR/config/octet/presets.jsonc" "$OCT_DIR/presets.jsonc"

  for f in "$REPO_DIR/bin/oct" "$REPO_DIR/extensions/occams-lineup/occams-lineup"; do
    [[ -x "$f" ]] || run chmod +x -- "$f"
  done
  link_file "$REPO_DIR/bin/oct" "$BIN_DIR/oct"
}

if $INSTALL_OC; then install_oc; fi
if $INSTALL_OCT; then install_oct; fi

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "[note] $BIN_DIR is not on PATH; add it to run installed launchers directly" ;;
esac

echo "Done. Note: occams-agentic wires shared prompts/commands and ~/.octet/AGENTS.md (bootstrap.sh --update)."
echo "Next steps:"
if $INSTALL_OC; then
  echo "  opencode plugin add oh-my-opencode-slim@3.0.9   # warm OpenCode v2 plugin cache"
  echo "  oc doctor && oc presets"
fi
if $INSTALL_OCT; then
  echo "  octet extension install octet-subagents         # enable Octet Team mode delegation"
  echo "  oct doctor && oct presets"
fi
