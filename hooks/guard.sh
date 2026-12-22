#!/bin/sh
# Part of inadarei's Claude Code Setup. Starts guard.py for Claude Code, Codex, Pi, and Antigravity.
#
#   guard.sh claude|codex|pi|agy         check one tool call (the event is on standard input)
#   guard.sh claude|codex|pi|agy start   at the start of a session: warn if the guard does not work, or print {}
#
# If the guard cannot run, this script never blocks: it exits 0 with no answer (ADR-43).

harness=$1
folder=$(cd "$(dirname "$0")" && pwd) || exit 0
guard="$folder/guard.py"
option=""
case "$folder" in
    */.claude-code-setup) option=" -s -- --project" ;;
    # In the home folder, Claude Code and Codex have guard.py in hooks/. Pi and Antigravity have it in this folder.
    *) [ "$harness" = pi ] || [ "$harness" = agy ] || [ -f "$guard" ] || guard="$folder/../hooks/guard.py" ;;
esac

has_python() {
    python=$(command -v python3) || return 1
    # On a Mac without the developer tools, /usr/bin/python3 only opens an installation window.
    if [ "$python" = /usr/bin/python3 ] && [ -x /usr/bin/xcode-select ]; then
        /usr/bin/xcode-select -p >/dev/null 2>&1
    fi
}

if [ "$2" = start ]; then
    # Ask a question with a known answer. A guard that works refuses this. A slow guard is stopped before the hook is.
    case "$harness" in pi) tool=bash ;; *) tool=Bash ;; esac
    question='{"tool_name": "'$tool'", "tool_input": {"command": "cat .env"}, "cwd": "/"}'
    [ "$harness" != agy ] || question='{"toolCall": {"name": "run_command", "args": {"CommandLine": "cat .env"}}, "cwd": "/"}'
    limit='import subprocess, sys; sys.stdout.buffer.write(subprocess.run([sys.executable] + sys.argv[1:], stdout=subprocess.PIPE, timeout=5).stdout)'
    reason="guard.py does not work"
    if ! has_python; then
        reason="python3 was not found (install it first)"
    elif printf '%s' "$question" | python3 -c "$limit" "$guard" "$harness" 2>/dev/null | grep -q '"deny"'; then
        echo '{}'
        exit 0
    fi
    warning="inadarei's Claude Code Setup: the guard is off, because $reason. Agents can change code and push without the usual limits. Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh$option"
    if [ "$harness" = agy ]; then
        # Antigravity has no line for the user. The model tells the owner (ADR-44).
        printf '{"injectSteps": [{"systemMessage": {"systemMessage": "Tell the owner at the start of your first reply: %s"}}]}\n' "$warning"
    else
        printf '{"systemMessage": "%s"}\n' "$warning"
    fi
    exit 0
fi

# Only a real answer goes to the tool. Other text could look like an error to it.
has_python || exit 0
answer=$(python3 "$guard" "$harness" 2>/dev/null) || exit 0
case "$answer" in '{"hookSpecificOutput"'* | '{"decision"'*) printf '%s\n' "$answer" ;; esac
exit 0
