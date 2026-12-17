#!/bin/sh
# Part of inadarei's Claude Code Setup. Starts guard.py for Claude Code, Codex, and Pi.
#
#   guard.sh claude|codex|pi         check one tool call (the event is on standard input)
#   guard.sh claude|codex|pi start   at the start of a session: warn if the guard does not work
#
# If the guard cannot run, this script never blocks: it prints nothing and exits 0.

harness=$1
folder=$(cd "$(dirname "$0")" && pwd) || exit 0

has_python() {
    python=$(command -v python3) || return 1
    # On a Mac without the developer tools, /usr/bin/python3 only opens an installation window.
    if [ "$python" = /usr/bin/python3 ] && [ -x /usr/bin/xcode-select ]; then
        /usr/bin/xcode-select -p >/dev/null 2>&1
    fi
}

run_guard() {
    has_python && python3 "$folder/guard.py" "$harness" 2>/dev/null
}

if [ "$2" = start ]; then
    # Ask a question with a known answer. A guard that works refuses this.
    case "$harness" in pi) tool=bash ;; *) tool=Bash ;; esac
    question='{"tool_name": "'$tool'", "tool_input": {"command": "cat .env"}, "cwd": "/"}'
    if has_python; then
        reason="guard.py does not work"
    else
        reason="python3 was not found"
    fi
    if ! printf '%s' "$question" | run_guard | grep -q '"deny"'; then
        printf '{"systemMessage": "inadarei'\''s Claude Code Setup: the guard is off, because %s. Agents can change code and push without the usual limits."}\n' "$reason"
    fi
    exit 0
fi

# Only a real answer goes to the tool. Other text could look like an error to it.
answer=$(run_guard) || exit 0
case "$answer" in '{"hookSpecificOutput"'*) printf '%s\n' "$answer" ;; esac
exit 0
