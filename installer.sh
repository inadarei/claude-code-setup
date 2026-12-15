#!/bin/sh
# Installs AGENTS.md, the Claude Code settings, and the guard hook for the tools
# on this computer.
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

# confirm <question>: true only if the user answers yes.
confirm() {
    [ "$have_tty" = yes ] || return 1
    printf '%s [N/y] ' "$1" >&3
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
        if ! confirm "$2 exists. Should I overwrite"; then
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

# write_merge_script <file>: the Python program that adds the hook entry.
# "check" changes nothing. Exit 0: the entry is there. Exit 10: it is not there.
write_merge_script() {
    cat >"$1" <<'PY'
import json, os, stat, sys, tempfile

ENTRY = {
    "matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow",
    "hooks": [{"type": "command", "command": 'python3 "$HOME/.claude/hooks/guard.py"', "timeout": 10, "onFailure": "block"}],
}


def merge(action, path):
    path = os.path.realpath(path)  # keep a symbolic link: write to its target
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        mode = stat.S_IMODE(os.stat(path).st_mode)
    except FileNotFoundError:
        mask = os.umask(0)
        os.umask(mask)
        data, mode = {}, 0o666 & ~mask
    entries = data.setdefault("hooks", {}).setdefault("PreToolUse", [])
    if not isinstance(entries, list):
        raise ValueError("PreToolUse is not a list")
    if any(".claude/hooks/guard.py" in h.get("command", "") for e in entries for h in e.get("hooks", [])):
        return 0
    if action == "check":
        return 10
    entries.append(ENTRY)
    fd, new = tempfile.mkstemp(prefix=".settings.", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.chmod(new, mode)
        os.replace(new, path)  # the file is never partly written
    finally:
        if os.path.exists(new):
            os.unlink(new)
    return 0


try:
    sys.exit(merge(*sys.argv[1:]))
except Exception as error:
    sys.exit("Error: %s: %s" % (sys.argv[2], error))
PY
}

# Install the guard hook script, then add its entry to settings.json.
# Python reads nothing from standard input: it can be this script.
install_guard_hook() {
    guard="$claude_dir/hooks/guard.py"
    user_settings="$claude_dir/settings.json"

    if ! python3 -I -c 'import json' </dev/null >/dev/null 2>&1; then
        printf '\nThe guard hook is not installed: the hook and the settings change need python3.\n'
        return 0
    fi

    fetch hooks/guard.py "$tmp_dir/guard.py"
    if [ -s "$tmp_dir/guard.py" ] && [ ! -d "$claude_dir/hooks" ] &&
        ! mkdir "$claude_dir/hooks"; then
        add_failed "$guard (cannot make the folder)"
    elif install_file "$tmp_dir/guard.py" "$guard"; then
        chmod +x "$guard" || add_failed "$guard (cannot make it executable)"
    fi

    # An entry without a good script blocks all tools.
    if [ ! -s "$guard" ] ||
        ! python3 -I -c 'import sys; compile(open(sys.argv[1], "rb").read(), sys.argv[1], "exec")' \
            "$guard" </dev/null >/dev/null 2>&1; then
        add_failed "$user_settings (hook not added: $guard is missing or damaged)"
        return 1
    fi

    if [ -e "$user_settings" ] && [ ! -f "$user_settings" ]; then
        add_failed "$user_settings (not a regular file)"
        return 1
    fi
    merge="$tmp_dir/merge.py"
    write_merge_script "$merge"
    python3 -I "$merge" check "$user_settings" </dev/null
    case $? in
        0) return 0 ;;
        10) ;;
        *)
            add_failed "$user_settings (cannot read it as JSON settings; file not changed)"
            return 1
            ;;
    esac

    note=""
    if [ -e "$user_settings" ]; then
        if ! confirm "$user_settings exists. Should I add the guard hook to it"; then
            add_skipped "$user_settings"
            return 1
        fi
        if ! make_backup "$user_settings"; then
            add_failed "$user_settings (cannot make a backup; file not changed)"
            return 1
        fi
        note="; backup: $backup"
    fi
    if ! python3 -I "$merge" write "$user_settings" </dev/null; then
        add_failed "$user_settings (cannot write; file not changed)"
        return 1
    fi
    add_installed "$user_settings (guard hook added$note)"
    hook_added=yes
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
    hook_added=no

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
        install_guard_hook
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
    if [ "$hook_added" = yes ]; then
        printf '\nOpen Claude Code sessions can get the guard hook immediately.\n'
        printf 'To remove it: first delete the PreToolUse entry with guard.py from\n%s,\nthen delete %s.\n' \
            "$claude_dir/settings.json" "$claude_dir/hooks/guard.py"
    fi
    [ -z "$failed" ] || exit 1
    exit 0
}

main "$@"
