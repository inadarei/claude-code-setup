#!/bin/sh
# Installs AGENTS.md and the Claude Code settings for the tools on this computer.
# Usage: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
#
# All code is in functions, and main is called on the last line. Thus, an
# incomplete download runs nothing.

# Show a message on standard error.
warn() {
    printf '%s\n' "$*" >&2
}

add_installed() { installed="$installed
  $1"; }
add_skipped() { skipped="$skipped
  $1"; }
add_failed() { failed="$failed
  $1"; }

# download <url> <file>: standard input can be the script, so do not read it.
download() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$1" -o "$2" </dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$2" "$1" </dev/null
    else
        warn "Error: neither curl nor wget found. Install one of them and try again."
        return 1
    fi
}

# fetch <source path> <temporary file>: an empty download is a failure.
# On failure there is no temporary file, and install_file reports it.
fetch() {
    if download "$repo_raw/$1" "$2" && [ -s "$2" ]; then
        return 0
    fi
    warn "Error: cannot download $repo_raw/$1"
    rm -f "$2"
}

# confirm_overwrite <destination>: true only if the user answers yes.
confirm_overwrite() {
    [ "$have_tty" = yes ] || return 1
    printf '%s exists. Should I overwrite [N/y] ' "$1" >&3
    read -r answer <&3 || return 1
    case "$answer" in
        y | Y | yes) return 0 ;;
        *) return 1 ;;
    esac
}

# make_backup <file>: sets $backup. Never writes to a file that exists.
make_backup() {
    backup_base="$1.backup.$(date +%Y%m%d%H%M%S)"
    backup="$backup_base"
    n=0
    while [ -e "$backup" ] || [ -L "$backup" ]; do
        n=$((n + 1))
        backup="$backup_base.$n"
    done
    # noclobber (set -C) makes the shell refuse a file that appeared meanwhile.
    (umask 077 && set -C && : >"$backup") 2>/dev/null || return 1
    if cp -p "$1" "$backup" && cmp -s "$1" "$backup"; then
        return 0
    fi
    rm -f "$backup"
    return 1
}

# install_file <temporary file> <destination>
install_file() {
    if [ ! -s "$1" ]; then
        add_failed "$2 (download failed)"
        return 1
    fi

    if [ -e "$2" ]; then
        if [ ! -f "$2" ]; then
            add_failed "$2 (not a regular file)"
            return 1
        fi
        if ! confirm_overwrite "$2"; then
            add_skipped "$2"
            return 1
        fi
        if ! make_backup "$2"; then
            add_failed "$2 (cannot make a backup; file not changed)"
            return 1
        fi
        # Write into the file: this keeps symbolic links and permissions.
        if ! cat "$1" >"$2"; then
            add_failed "$2 (cannot write; backup: $backup)"
            return 1
        fi
        add_installed "$2 (backup: $backup)"
        return 0
    fi

    if ! cat "$1" >"$2"; then
        # Remove an incomplete new file, but keep a symbolic link.
        [ -L "$2" ] || rm -f "$2"
        add_failed "$2 (cannot write)"
        return 1
    fi
    add_installed "$2"
}

main() {
    if [ -z "${HOME:-}" ]; then
        warn "Error: HOME is not set."
        exit 1
    fi

    repo_raw="${INSTALLER_REPO_RAW:-https://raw.githubusercontent.com/inadarei/claude-code-setup/main}"
    claude_dir="$HOME/.claude"
    codex_dir="${CODEX_HOME:-$HOME/.codex}"
    gemini_dir="$HOME/.gemini"
    grok_dir="$HOME/.grok"
    installed=""
    skipped=""
    failed=""
    settings_installed=no

    if [ ! -d "$claude_dir" ] && [ ! -d "$codex_dir" ] &&
        [ ! -d "$gemini_dir" ] && [ ! -d "$grok_dir" ]; then
        printf 'No tool folder found. Nothing to install.\n'
        printf 'Looked for:\n  %s\n  %s\n  %s\n  %s\n' \
            "$claude_dir" "$codex_dir" "$gemini_dir" "$grok_dir"
        exit 0
    fi

    tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/installer.XXXXXX") || {
        warn "Error: cannot make a temporary folder."
        exit 1
    }
    trap 'rm -rf "$tmp_dir"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    # Open the terminal to test it: /dev/tty can look readable without one.
    have_tty=no
    if (exec 3<>/dev/tty) 2>/dev/null; then
        exec 3<>/dev/tty
        have_tty=yes
    fi

    agents="$tmp_dir/AGENTS.md"
    settings="$tmp_dir/settings.local.json"
    fetch AGENTS.md "$agents"

    if [ -d "$claude_dir" ]; then
        fetch .claude/settings.local.json "$settings"
        install_file "$agents" "$claude_dir/CLAUDE.md"
        if install_file "$settings" "$claude_dir/settings.local.json"; then
            settings_installed=yes
        fi
    fi
    if [ -d "$codex_dir" ]; then
        install_file "$agents" "$codex_dir/AGENTS.md"
    fi
    if [ -d "$gemini_dir" ]; then
        if [ -d "$gemini_dir/config" ] || [ ! -s "$agents" ] ||
            mkdir "$gemini_dir/config"; then
            install_file "$agents" "$gemini_dir/config/AGENTS.md"
        else
            add_failed "$gemini_dir/config/AGENTS.md (cannot make the folder)"
        fi
    fi
    if [ -d "$grok_dir" ]; then
        install_file "$agents" "$grok_dir/AGENTS.md"
    fi

    [ -z "$installed" ] || printf '\nInstalled:%s\n' "$installed"
    [ -z "$skipped" ] || printf '\nSkipped (file exists, not changed):%s\n' "$skipped"
    [ -z "$failed" ] || printf '\nFailed:%s\n' "$failed" >&2
    if [ "$settings_installed" = yes ]; then
        printf '\nWarning: the installed settings enable bypassPermissions: Claude Code does most actions without a permission prompt.\n'
    fi
    [ -z "$failed" ] || exit 1
    exit 0
}

main "$@"
