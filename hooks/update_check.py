#!/usr/bin/env python3
"""SessionStart hook for Claude Code and Codex: one line for the user if a newer version of claude-code-setup exists (ADR-31).
Once a local calendar day, from 11:00, an interactive session also gets a note for the model: it tells the owner (ADR-42).

One time a day, it also checks the setup on the connected Herdr machines, in a separate process (ADR-43).

The Codex hook (ADR-35) and the Pi extension (ADR-34) give their own folder for the saved files as the argument.
Antigravity (ADR-44) also gives the argument "agy": there is no line, only the note for the model, and a sub-agent gets nothing.

It never updates, and it never fails a session: each error gives no output and exit 0.
"""
import json, os, re, shutil, subprocess, sys, threading, time

REPO = "https://raw.githubusercontent.com/inadarei/claude-code-setup/main"
FOLDER = sys.argv[1] if sys.argv[1:] else os.path.expanduser("~/.claude/claude-code-setup")
AGY = sys.argv[2:] == ["agy"]
CACHE = os.path.join(FOLDER, "update-check.json")  # {"next": time of the next request, "latest": version, "told": local date of the last note}
MACHINES = os.path.join(FOLDER, "machines.json")  # {"next": time of the next check, "machines": {name: "no setup" or "version 1.0"}, "told": {name: local date of the last note}}
HOUR = 3600
LIMIT = 3 * HOUR
LOUD_FROM = 11  # local hour
LINE = "inadarei's Claude Code Setup %s is available (you have %s). Update: curl -fsSL %s/installer.sh | sh"
MACHINES_LINE = "The setup is missing or old on these Herdr machines: %s. Install it there: curl -fsSL %s/installer.sh | sh"


def numbers(text):
    """"1.10" -> (1, 10). All other text is an error: it is never printed."""
    if not re.fullmatch(r"[0-9]{1,6}\.[0-9]{1,6}", text):
        raise ValueError("not a version number")
    return tuple(int(n) for n in text.split("."))


def load():
    """Each part of the file is checked alone: a damaged part does not reset the others."""
    result = {"next": 0, "latest": "0.0", "told": ""}
    try:
        with open(CACHE, encoding="utf-8") as f:
            cache = json.load(f)
    except Exception:  # no file, or a damaged file
        return result
    try:
        numbers(cache["latest"])
        result.update(next=float(cache["next"]), latest=cache["latest"])
    except Exception:
        pass
    if isinstance(cache, dict) and isinstance(cache.get("told"), str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", cache["told"]):
        result["told"] = cache["told"]
    return result


def save(cache, path=CACHE):
    temporary = "%s.%d" % (path, os.getpid())
    with open(temporary, "w", encoding="utf-8") as f:
        json.dump(cache, f)
    os.replace(temporary, path)


def load_machines():
    """As load(): only good values."""
    try:
        with open(MACHINES, encoding="utf-8") as f:
            saved = json.load(f)
        parts = {k: saved[k] if isinstance(saved.get(k), dict) else {} for k in ("machines", "told")}
        machines = {n: p for n, p in parts["machines"].items() if re.fullmatch(r"[\w.-]{1,64}", n) and re.fullmatch(r"no setup|version [0-9.]+", str(p))}
        return {"next": saved["next"] if isinstance(saved.get("next"), (int, float)) else 0, "machines": machines, "told": parts["told"]}
    except Exception:  # no file, or a damaged file
        return {"next": 0, "machines": {}, "told": {}}


def check_machines(newest):
    """Read the version of the setup on each connected machine, and save the ones that need it. A machine that fails is skipped."""
    place = os.path.relpath(os.path.join(FOLDER, "version"), os.path.expanduser("~"))
    if place.startswith(".."):
        return  # the folder on the other machine is not known
    run = lambda *args: subprocess.run(["hc", *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15, check=True).stdout.decode()
    found = {}
    for machine in json.loads(run("machine", "ls", "--json"))["machines"]:
        try:
            if machine["state"] != "connected":
                continue
            script = 'if [ -f "$HOME/$1" ]; then cat "$HOME/$1"; else echo none; fi'
            version = run("exec", "--on", machine["name"], "--timeout", "5", "--", "sh", "-c", script, "sh", place).strip()
            if version == "none":
                found[machine["name"]] = "no setup"
            elif numbers(version) < numbers(newest):
                found[machine["name"]] = "version " + version
        except Exception:
            pass
    save(dict(load_machines(), machines=found), MACHINES)


def start_machine_check(newest):
    """Start check_machines in a process that the session does not wait for. Its result is for the next session."""
    saved, now = load_machines(), time.time()
    if now < saved["next"] <= now + 24 * HOUR or not shutil.which("hc"):
        return
    save(dict(saved, next=now + 24 * HOUR), MACHINES)
    subprocess.Popen([sys.executable, os.path.abspath(__file__), FOLDER, "machines", newest], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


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


def attended():
    """As interactive(), but an error is the answer False: the line must still appear."""
    try:
        return interactive()
    except Exception:
        return False


def interactive():
    """True only in an interactive session of Claude Code or Codex. The hook has no terminal, and the input is the same in both modes (ADR-42).
    The parent process (or the one above it, if a shell starts the hook) says which tool it is. Claude Code sets
    CLAUDE_CODE_SESSION_ATTENDED for its hooks; without it, and for Codex, the command line says it. If it is not certain, the answer is False."""
    pid = os.getppid()
    for _ in range(2):
        out = subprocess.run(["ps", "-o", "ppid=,args=", "-p", str(pid)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2).stdout.decode("utf-8", "replace").split(None, 1)
        if len(out) < 2:
            return False
        words = out[1].split()
        for i, word in enumerate(words[:2]):
            name = os.path.basename(word)
            if name == "claude":
                attended = os.environ.get("CLAUDE_CODE_SESSION_ATTENDED")
                if attended in ("0", "1"):
                    return attended == "1"
                return not any(w in ("-p", "--print") or w.startswith(("--print=", "--output-format", "--input-format")) for w in words[i + 1:])
            if name == "codex":
                return not {"exec", "e"} & set(words[i + 1:])
            if name == "agy" and AGY:
                return not any(w in ("-p", "--print", "--prompt") or w.startswith(("--print=", "--prompt=")) for w in words[i + 1:])
        pid = int(out[0])
    return False


def main():
    if os.environ.get("AGENT_ROLE") == "worker" or os.environ.get("CLAUDE_CODE_SETUP_NO_UPDATE_CHECK") == "1":
        return
    if AGY:
        event = json.load(sys.stdin)
        if event.get("rootConversationId", event.get("conversationId")) != event.get("conversationId"):
            return  # a built-in sub-agent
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
            cache.update(next=now + LIMIT, latest=result[0])
            save(cache)
    answer, notes = {}, []  # notes: the text, and the file that gets the new date
    clock = time.localtime(now)
    today = time.strftime("%Y-%m-%d", clock)
    if numbers(cache["latest"]) > numbers(installed):
        answer["systemMessage"] = LINE % (cache["latest"], installed, REPO)
        if cache["told"] != today:
            notes.append((answer["systemMessage"], dict(cache, told=today), CACHE))
    saved = load_machines()
    due = sorted(n for n in saved["machines"] if saved["told"].get(n) != today)
    if due:
        line = MACHINES_LINE % (", ".join("%s (%s)" % (n, saved["machines"][n]) for n in due), REPO)
        notes.append((line, dict(saved, told=dict(saved["told"], **{n: today for n in due})), MACHINES))
    if notes and clock.tm_hour >= LOUD_FROM and attended():
        lines = []
        for line, content, path in notes:
            try:
                save(content, path)  # first: one note a day, also if the session stops now
                lines.append(line)
            except Exception:
                pass  # no note of this type
        if lines:
            answer["hookSpecificOutput"] = {"hookEventName": "SessionStart", "additionalContext": "Tell the owner once, at the start of your first reply: " + " ".join(lines)}
    if AGY:  # Antigravity has no line for the user, only steps for the model
        note = answer.get("hookSpecificOutput", {}).get("additionalContext")
        answer = {"injectSteps": [{"systemMessage": {"systemMessage": note}}]} if note else {}
    if answer:
        print(json.dumps(answer), flush=True)
    start_machine_check(max(installed, cache["latest"], key=numbers))


if __name__ == "__main__":
    try:
        check_machines(sys.argv[3]) if sys.argv[2:3] == ["machines"] else main()
    except Exception:
        pass
    sys.exit(0)
