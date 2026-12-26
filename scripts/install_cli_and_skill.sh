#!/usr/bin/env bash
set -euo pipefail

APP_PATH="/Applications/TunnelBar.app"
BIN_DIR=""
DRY_RUN=0
INSTALL_CLI=1
INSTALL_SKILL=1
ONLY_CLI=0
ONLY_SKILL=0
SKILL_NAME="tunnelbar"
SKILL_DIRS=()
CLEANUP_PATHS=()

usage() {
    cat <<'EOF'
Usage: ./scripts/install_cli_and_skill.sh [options]
       ./scripts/install_cli_and_skill.sh -h|--help

Link the TunnelBar CLI (`tunnelbar`) onto PATH and install a clean regular-file
copy of `skills/tunnelbar` into local Agent skill directories.

Options:
  --app <path>        Path to TunnelBar.app (default: /Applications/TunnelBar.app).
  --bin-dir <dir>     Target directory for the `tunnelbar` symlink
                      (default: /opt/homebrew/bin if writable, else $HOME/.local/bin).
  --skill-dir <dir>   Target parent directory for the `tunnelbar` skill (repeatable;
                      default: existing dirs among $HOME/.agents/skills,
                      $HOME/.claude/skills, $HOME/.codex/skills,
                      $HOME/.gemini/config/skills, or $HOME/.agents/skills if none exist).
  --only-cli          Install only the `tunnelbar` CLI symlink.
  --only-skill        Install only the `tunnelbar` Agent Skill.
  --dry-run           Validate prerequisites and print planned changes without writing.
  -h, --help          Show this help message and exit.
EOF
}

cleanup() {
    local p
    if [[ ${#CLEANUP_PATHS[@]} -gt 0 ]]; then
        for p in "${CLEANUP_PATHS[@]}"; do
            if [[ -n "$p" && -e "$p" ]]; then
                rm -rf -- "$p"
            fi
        done
    fi
}
trap cleanup EXIT

strip_trailing_slashes() {
    local p="$1"
    while [[ "$p" != "/" && "$p" == */ ]]; do
        p="${p%/}"
    done
    printf '%s' "$p"
}

resolve_dir_path() {
    local target
    target="$(strip_trailing_slashes "$1")"
    if [[ -d "$target" ]]; then
        (cd "$target" && pwd -P)
        return 0
    fi
    local cur="$target"
    local suffix=""
    local base parent
    while [[ ! -d "$cur" ]]; do
        base="$(basename "$cur")"
        parent="$(dirname "$cur")"
        if [[ "$parent" == "$cur" ]]; then
            break
        fi
        if [[ -z "$suffix" ]]; then
            suffix="$base"
        else
            suffix="$base/$suffix"
        fi
        cur="$parent"
    done
    if [[ -d "$cur" ]]; then
        local resolved_parent
        resolved_parent="$(cd "$cur" && pwd -P)"
        if [[ "$resolved_parent" == "/" ]]; then
            printf '/%s' "$suffix"
        elif [[ -n "$suffix" ]]; then
            printf '%s/%s' "$resolved_parent" "$suffix"
        else
            printf '%s' "$resolved_parent"
        fi
    else
        printf '%s' "$target"
    fi
}

is_dir_on_path() {
    local target_raw target_real entry entry_raw entry_real
    target_raw="$(strip_trailing_slashes "$1")"
    target_real="$(resolve_dir_path "$target_raw")"
    local IFS=':'
    local path_entries=()
    read -r -a path_entries <<< "${PATH:-}"
    if [[ ${#path_entries[@]} -eq 0 ]]; then
        return 1
    fi
    for entry in "${path_entries[@]}"; do
        [[ -n "$entry" ]] || continue
        entry_raw="$(strip_trailing_slashes "$entry")"
        if [[ "$entry_raw" == "$target_raw" ]]; then
            return 0
        fi
        if [[ -d "$entry_raw" ]]; then
            entry_real="$(cd "$entry_raw" && pwd -P)"
            if [[ "$entry_real" == "$target_real" ]]; then
                return 0
            fi
        fi
    done
    return 1
}

ensure_not_inside_skill_source() {
    local target_resolved="$1"
    local dest_pkg_resolved
    if [[ "$target_resolved" == "/" ]]; then
        dest_pkg_resolved="/$SKILL_NAME"
    else
        dest_pkg_resolved="$target_resolved/$SKILL_NAME"
    fi
    if [[ "$dest_pkg_resolved" == "$SKILL_SOURCE_REAL" ]]; then
        echo "ERROR: Refusing to install skill over source directory: $SKILL_SOURCE_REAL" >&2
        exit 1
    fi
    case "$target_resolved/" in
        "$SKILL_SOURCE_REAL/"*)
            echo "ERROR: Refusing to write inside source skill directory: $SKILL_SOURCE_REAL" >&2
            exit 1
            ;;
    esac
}

stage_skill_copy() {
    local src="$1"
    local dst="$2"
    mkdir -p "$dst"
    local rel src_file dst_file dst_parent
    while IFS= read -r -d '' rel; do
        rel="${rel#./}"
        src_file="$src/$rel"
        [[ -f "$src_file" && ! -L "$src_file" ]] || continue
        dst_file="$dst/$rel"
        dst_parent="$(dirname "$dst_file")"
        mkdir -p "$dst_parent"
        cp -p "$src_file" "$dst_file"
    done < <(
        cd "$src" && find . \
            \( -type d -name '__pycache__' -prune \) -o \
            \( -type l -prune \) -o \
            \( -type f ! -name '.DS_Store' ! -name '*.pyc' -print0 \)
    )
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --only-cli)
            ONLY_CLI=1
            shift
            ;;
        --only-skill)
            ONLY_SKILL=1
            shift
            ;;
        --app)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --app requires a non-empty path" >&2; exit 2; }
            APP_PATH="$2"
            shift 2
            ;;
        --app=*)
            APP_PATH="${1#--app=}"
            [[ -n "$APP_PATH" ]] || { echo "ERROR: --app requires a non-empty path" >&2; exit 2; }
            shift
            ;;
        --bin-dir)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --bin-dir requires a non-empty directory" >&2; exit 2; }
            BIN_DIR="$2"
            shift 2
            ;;
        --bin-dir=*)
            BIN_DIR="${1#--bin-dir=}"
            [[ -n "$BIN_DIR" ]] || { echo "ERROR: --bin-dir requires a non-empty directory" >&2; exit 2; }
            shift
            ;;
        --skill-dir)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --skill-dir requires a non-empty directory" >&2; exit 2; }
            SKILL_DIRS+=("$2")
            shift 2
            ;;
        --skill-dir=*)
            skill_dir_val="${1#--skill-dir=}"
            [[ -n "$skill_dir_val" ]] || { echo "ERROR: --skill-dir requires a non-empty directory" >&2; exit 2; }
            SKILL_DIRS+=("$skill_dir_val")
            shift
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "$ONLY_CLI" -eq 1 && "$ONLY_SKILL" -eq 1 ]]; then
    echo "ERROR: --only-cli and --only-skill cannot be used together." >&2
    exit 2
fi
if [[ "$ONLY_CLI" -eq 1 ]]; then
    INSTALL_SKILL=0
fi
if [[ "$ONLY_SKILL" -eq 1 ]]; then
    INSTALL_CLI=0
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
SKILL_SOURCE="$PROJECT_DIR/skills/$SKILL_NAME"
SKILL_SOURCE_REAL=""
if [[ -d "$SKILL_SOURCE" ]]; then
    SKILL_SOURCE_REAL="$(cd "$SKILL_SOURCE" && pwd -P)"
fi

INSTALLED_CLI_SUMMARY=""
INSTALLED_SKILLS=()
CLI_TARGET=""

if [[ "$INSTALL_CLI" -eq 1 ]]; then
    APP_PATH="$(strip_trailing_slashes "$APP_PATH")"
    if [[ ! -d "$APP_PATH" ]]; then
        echo "ERROR: TunnelBar app bundle not found at $APP_PATH (build and install with ./scripts/build_app.sh --release --install or pass --app <path>)." >&2
        exit 1
    fi
    APP_ABS="$(cd "$APP_PATH" && pwd -P)"
    CLI_TARGET="$APP_ABS/Contents/MacOS/TunnelBar"
    if [[ ! -f "$CLI_TARGET" || ! -x "$CLI_TARGET" ]]; then
        echo "ERROR: TunnelBar executable not found or not executable at $CLI_TARGET" >&2
        exit 1
    fi

    if [[ -z "$BIN_DIR" ]]; then
        if [[ -d "/opt/homebrew/bin" && -w "/opt/homebrew/bin" ]]; then
            BIN_DIR="/opt/homebrew/bin"
        else
            BIN_DIR="$HOME/.local/bin"
        fi
    fi
    BIN_DIR="$(strip_trailing_slashes "$BIN_DIR")"
    if [[ -e "$BIN_DIR" && ! -d "$BIN_DIR" ]]; then
        echo "ERROR: --bin-dir target exists and is not a directory: $BIN_DIR" >&2
        exit 1
    fi
    if [[ -n "$SKILL_SOURCE_REAL" ]]; then
        bin_dir_resolved="$(resolve_dir_path "$BIN_DIR")"
        case "$bin_dir_resolved/" in
            "$SKILL_SOURCE_REAL/"*)
                echo "ERROR: Refusing to link CLI inside source skill directory: $SKILL_SOURCE_REAL" >&2
                exit 1
                ;;
        esac
    fi

    dest_link="$BIN_DIR/tunnelbar"
    if [[ -d "$dest_link" && ! -L "$dest_link" ]]; then
        echo "ERROR: $dest_link is a directory; refusing to overwrite." >&2
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[dry-run] Link CLI: $dest_link -> $CLI_TARGET"
        INSTALLED_CLI_SUMMARY="$dest_link -> $CLI_TARGET"
    else
        mkdir -p "$BIN_DIR"
        cli_stage_dir="$(mktemp -d "$BIN_DIR/.tunnelbar-cli-stage.XXXXXX")"
        CLEANUP_PATHS+=("$cli_stage_dir")
        tmp_link="$cli_stage_dir/tunnelbar"
        ln -s "$CLI_TARGET" "$tmp_link"
        if ! mv -f "$tmp_link" "$dest_link"; then
            echo "ERROR: Failed to link $dest_link -> $CLI_TARGET" >&2
            exit 1
        fi
        rm -rf -- "$cli_stage_dir"
        INSTALLED_CLI_SUMMARY="$dest_link -> $CLI_TARGET"
    fi
fi

if [[ "$INSTALL_SKILL" -eq 1 ]]; then
    if [[ ! -d "$SKILL_SOURCE" || ! -f "$SKILL_SOURCE/SKILL.md" || -L "$SKILL_SOURCE/SKILL.md" ]]; then
        echo "ERROR: Valid skill source not found at $SKILL_SOURCE/SKILL.md" >&2
        exit 1
    fi

    if [[ ${#SKILL_DIRS[@]} -eq 0 ]]; then
        for candidate in \
            "$HOME/.agents/skills" \
            "$HOME/.claude/skills" \
            "$HOME/.codex/skills" \
            "$HOME/.gemini/config/skills"
        do
            if [[ -d "$candidate" ]]; then
                SKILL_DIRS+=("$candidate")
            fi
        done
        if [[ ${#SKILL_DIRS[@]} -eq 0 ]]; then
            SKILL_DIRS+=("$HOME/.agents/skills")
        fi
    fi

    DEDUP_SKILL_DIRS=()
    SEEN_SKILL_RESOLVED=()
    for raw_dir in "${SKILL_DIRS[@]}"; do
        clean_dir="$(strip_trailing_slashes "$raw_dir")"
        if [[ -e "$clean_dir" && ! -d "$clean_dir" ]]; then
            echo "ERROR: --skill-dir target exists and is not a directory: $clean_dir" >&2
            exit 1
        fi
        resolved_dir="$(resolve_dir_path "$clean_dir")"
        ensure_not_inside_skill_source "$resolved_dir"

        already_seen=0
        if [[ ${#SEEN_SKILL_RESOLVED[@]} -gt 0 ]]; then
            for seen in "${SEEN_SKILL_RESOLVED[@]}"; do
                if [[ "$seen" == "$resolved_dir" ]]; then
                    already_seen=1
                    break
                fi
            done
        fi
        if [[ "$already_seen" -eq 0 ]]; then
            SEEN_SKILL_RESOLVED+=("$resolved_dir")
            DEDUP_SKILL_DIRS+=("$clean_dir")
        fi
    done

    for skill_dir in "${DEDUP_SKILL_DIRS[@]}"; do
        dest_skill="$skill_dir/$SKILL_NAME"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[dry-run] Install skill: $dest_skill (from $SKILL_SOURCE)"
            INSTALLED_SKILLS+=("$dest_skill")
            continue
        fi

        mkdir -p "$skill_dir"
        stage_root="$(mktemp -d "$skill_dir/.tunnelbar-skill-stage.XXXXXX")"
        CLEANUP_PATHS+=("$stage_root")
        staged_pkg="$stage_root/$SKILL_NAME"
        stage_skill_copy "$SKILL_SOURCE" "$staged_pkg"

        if [[ ! -f "$staged_pkg/SKILL.md" || -L "$staged_pkg/SKILL.md" ]]; then
            echo "ERROR: Staged skill copy missing regular SKILL.md" >&2
            exit 1
        fi

        backup_path="$stage_root/backup-$SKILL_NAME"
        had_existing=0
        if [[ -e "$dest_skill" || -L "$dest_skill" ]]; then
            had_existing=1
            if ! mv "$dest_skill" "$backup_path"; then
                echo "ERROR: Cannot move existing $dest_skill aside. Previous copy was kept." >&2
                exit 1
            fi
        fi

        if ! mv "$staged_pkg" "$dest_skill"; then
            if [[ "$had_existing" -eq 1 && ( -e "$backup_path" || -L "$backup_path" ) ]]; then
                mv "$backup_path" "$dest_skill" || true
            fi
            echo "ERROR: Cannot move staged skill into $dest_skill. Previous copy was restored." >&2
            exit 1
        fi

        rm -rf -- "$stage_root"
        INSTALLED_SKILLS+=("$dest_skill")
    done
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Dry run complete (no files were modified)."
else
    echo "Summary:"
    if [[ -n "$INSTALLED_CLI_SUMMARY" ]]; then
        echo "  CLI:   $INSTALLED_CLI_SUMMARY"
    fi
    if [[ ${#INSTALLED_SKILLS[@]} -gt 0 ]]; then
        for installed in "${INSTALLED_SKILLS[@]}"; do
            echo "  Skill: $installed"
        done
    fi
fi

if [[ "$INSTALL_CLI" -eq 1 ]] && ! is_dir_on_path "$BIN_DIR"; then
    echo ""
    echo "WARNING: $BIN_DIR is not on your current PATH."
    echo "         Add it to your shell profile, for example:"
    echo "           export PATH=\"$BIN_DIR:\$PATH\""
fi
