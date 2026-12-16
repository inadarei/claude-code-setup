#!/usr/bin/env python3
"""SessionStart hook for Claude Code and Codex: one line for the user if a newer version of claude-code-setup exists (ADR-31).

The Codex hook (ADR-35) and the Pi extension (ADR-34) give their own folder for the saved files as the argument.

It never updates, and it never fails a session: each error gives no output and exit 0.
"""
import json, os, re, sys, threading, time

REPO = "https://raw.githubusercontent.com/inadarei/claude-code-setup/main"
FOLDER = sys.argv[1] if sys.argv[1:] else os.path.expanduser("~/.claude/claude-code-setup")
CACHE = os.path.join(FOLDER, "update-check.json")  # {"next": time of the next permitted request, "latest": version}
HOUR = 3600
LIMIT = 3 * HOUR


def numbers(text):
    """"1.10" -> (1, 10). All other text is an error: it is never printed."""
    if not re.fullmatch(r"[0-9]{1,6}\.[0-9]{1,6}", text):
        raise ValueError("not a version number")
    return tuple(int(n) for n in text.split("."))


def load():
    try:
        with open(CACHE, encoding="utf-8") as f:
            cache = json.load(f)
        numbers(cache["latest"])
        return {"next": float(cache["next"]), "latest": cache["latest"]}
    except Exception:  # no file, or a damaged file
        return {"next": 0, "latest": "0.0"}


def save(cache):
    temporary = "%s.%d" % (CACHE, os.getpid())
    with open(temporary, "w", encoding="utf-8") as f:
        json.dump(cache, f)
    os.replace(temporary, CACHE)


def download(result):
    try:
        import urllib.request
        url = (os.environ.get("INSTALLER_REPO_RAW") or REPO) + "/VERSION"
        request = urllib.request.Request(url, headers={"User-Agent": "update-check"})
        with urllib.request.urlopen(request, timeout=2) as response:
            text = response.read(64).decode("ascii").strip()
        numbers(text)
        result.append(text)
    except Exception:
        pass


def main():
    if os.environ.get("AGENT_ROLE") == "worker" or os.environ.get("CLAUDE_CODE_SETUP_NO_UPDATE_CHECK") == "1":
        return
    with open(os.path.join(FOLDER, "version"), encoding="ascii") as f:
        installed = f.read().strip()
    numbers(installed)
    cache, now = load(), time.time()
    if not now < cache["next"] <= now + LIMIT:  # a time that is too far in the future is an error of the clock
        # Save the retry limit first. If this fails, there is no request.
        cache["next"] = now + HOUR
        save(cache)
        result = []
        thread = threading.Thread(target=download, args=(result,), daemon=True)
        thread.start()
        thread.join(2)  # the timeout of urllib does not include the name lookup
        if result:
            cache = {"next": now + LIMIT, "latest": result[0]}
            save(cache)
    if numbers(cache["latest"]) > numbers(installed):
        print(json.dumps({"systemMessage": "inadarei's Claude Code Setup %s is available (you have %s). Update: curl -fsSL %s/installer.sh | sh" % (cache["latest"], installed, REPO)}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)
