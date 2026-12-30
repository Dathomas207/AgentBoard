#!/usr/bin/env python3
"""Agentboard feed: records what local Claude Code and ChatGPT (Codex) sessions are doing.

  python3 agentfeed.py install [claude] [chatgpt]     add the hooks (settings are backed up first)
  python3 agentfeed.py serve       receive hook events and write state.json
  python3 agentfeed.py uninstall [claude] [chatgpt]   remove the hooks
  python3 agentfeed.py status      print which apps are connected, as JSON

Standard library only. Listens on 127.0.0.1, sends nothing anywhere, and never
approves or answers anything.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("AGENTBOARD_PORT", "4777"))
URL = "http://127.0.0.1:%d" % PORT
DATA = os.environ.get("AGENTBOARD_DATA") or os.path.expanduser(
    "~/Library/Application Support/Agentboard")
CLAUDE = os.path.join(
    os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "settings.json")
CODEX = os.path.join(
    os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex"), "hooks.json")
MARK = "X-Agentboard"
# Output is discarded and failure ignored, so a stopped board never affects Claude.
def hook_cmd(source):
    cmd = ("curl -s -m 1 -o /dev/null -H '%s: 1' -H 'Content-Type: application/json' "
           "--data-binary @- %s/hook/%s 2>/dev/null || true" % (MARK, URL, source))
    return cmd + ("; echo '{}'" if source == "chatgpt" else "")  # Codex wants JSON back



EVENTS = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
          "PostToolUseFailure", "PermissionRequest", "Notification", "SubagentStart",
          "SubagentStop", "Stop", "StopFailure", "Interrupt", "SessionEnd"]
CODEX_EVENTS = [e for e in EVENTS if e not in ("PostToolUseFailure", "Notification", "StopFailure")]
NEEDS_NOTES = {"permission_prompt", "elicitation_dialog", "elicitation_url_dialog",
               "agent_needs_input"}
QUIET_AFTER = 10 * 60      # working, but no event for this long
DROP_AFTER = 12 * 60 * 60  # forget sessions that vanished without a SessionEnd

sessions = {}
lock = threading.Lock()
today = {}


def load_today():
    try:
        with open(os.path.join(DATA, "today.json"), encoding="utf-8") as f:
            saved = json.load(f)
        if isinstance(saved, dict):
            today.update(saved)
    except (OSError, ValueError):
        pass


def day(now):
    """Today's totals: prompts sent, turns finished, times and seconds agents were blocked."""
    date = time.strftime("%Y-%m-%d", time.localtime(now))
    if today.get("date") != date:
        today.clear()
        today.update(date=date, prompts=0, finished=0, blocks=0, blocked_s=0, longest_s=0)
    return today


def write_state():
    for name, data in (("state.json", snapshot()), ("today.json", dict(today))):
        tmp = os.path.join(DATA, name + ".tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f)
        os.replace(tmp, os.path.join(DATA, name))


def clip(value, n=220):
    text = " ".join(str(value or "").split())
    return text if len(text) <= n else text[:n - 1] + "…"


def describe_tool(e):
    name = str(e.get("tool_name") or "tool")
    args = e.get("tool_input")
    args = args if isinstance(args, dict) else {}
    if name == "AskUserQuestion":
        qs = args.get("questions")
        if isinstance(qs, list) and qs and isinstance(qs[0], dict):
            return clip(qs[0].get("question"))
        return "Has a question for you"
    if name == "ExitPlanMode":
        return "Plan ready for your review"
    path = args.get("file_path") or args.get("notebook_path")
    if path:
        return clip("%s %s" % (name, os.path.basename(str(path))))
    for key in ("description", "command", "pattern", "query", "url", "prompt"):
        if args.get(key):
            return clip("%s: %s" % (name, args[key]))
    return name.replace("mcp__", "").replace("__", " › ")


def handle(e, now=None, source="claude"):
    now = now or time.time()
    sid, ev = e.get("session_id"), e.get("hook_event_name")
    if not isinstance(sid, str) or not isinstance(ev, str):
        return
    sid = source + ":" + sid
    with lock:
        totals = day(now)

        def unblock(s):
            if s and s["status"] == "needs":
                waited = max(0, now - s["since"])
                totals["blocks"] += 1
                totals["blocked_s"] += waited
                totals["longest_s"] = max(totals["longest_s"], waited)
        if ev == "SessionEnd":
            unblock(sessions.pop(sid, None))
            return
        s = sessions.setdefault(sid, {
            "id": sid, "source": source, "project": "", "task": "", "status": "done", "detail": "Ready",
            "since": now, "seen": now, "agents": {}})
        s["seen"] = now
        if e.get("cwd") and not s["project"]:
            s["project"] = os.path.basename(str(e["cwd"]).rstrip("/")) or "/"

        def put(status, detail):
            if s["status"] != status:
                unblock(s)
                s["status"], s["since"] = status, now
            s["detail"] = clip(detail)

        sub = e.get("agent_id")
        if ev == "SubagentStart":
            s["agents"][str(sub)] = 1
        elif ev == "SubagentStop":
            s["agents"].pop(str(sub), None)
        elif ev == "UserPromptSubmit":
            s["task"], s["agents"] = clip(e.get("prompt")), {}
            totals["prompts"] += 1
            unblock(s)
            s["status"] = ""  # restart the timer for every prompt
            put("working", "Thinking")
        elif ev == "PreToolUse":
            if e.get("tool_name") in ("AskUserQuestion", "ExitPlanMode"):
                put("needs", describe_tool(e))
            elif not sub:
                put("working", describe_tool(e))
        elif ev in ("PostToolUse", "PostToolUseFailure"):
            # A finished tool also means any permission prompt was answered.
            if not sub or s["status"] == "needs":
                put("working", "Thinking" if s["status"] == "needs" else s["detail"])
        elif ev == "PermissionRequest":
            put("needs", "Allow " + describe_tool(e) + "?")
        elif ev == "Notification":
            if e.get("notification_type") in NEEDS_NOTES and s["status"] != "needs":
                put("needs", e.get("message") or "Waiting for you")
        elif ev == "Stop":
            totals["finished"] += 1
            put("done", e.get("last_assistant_message") or "Finished")
        elif ev == "StopFailure":
            put("error", e.get("last_assistant_message") or e.get("error") or "Stopped by an error")
        elif ev == "Interrupt":
            put("done", "Interrupted")


def snapshot():
    now = time.time()
    order = {"needs": 0, "error": 1, "quiet": 2, "working": 3, "done": 4}
    with lock:
        for sid in [k for k, s in sessions.items() if now - s["seen"] > DROP_AFTER]:
            del sessions[sid]
        out = []
        for s in sessions.values():
            c = dict(s, agents=len(s["agents"]))
            if c["status"] == "working" and now - c["seen"] > QUIET_AFTER:
                c["status"] = "quiet"
            out.append(c)
    # Stable order inside "working" so cards don't jump; newest first for "done".
    out.sort(key=lambda c: (order[c["status"]], -c["since"] if c["status"] == "done" else c["since"]))
    with lock:
        return {"now": now, "sessions": out, "today": dict(day(now))}


class Handler(BaseHTTPRequestHandler):
    def local(self):  # blocks other websites from reading the board via DNS tricks
        return self.headers.get("Host") in ("127.0.0.1:%d" % PORT, "localhost:%d" % PORT)

    def reply(self, code, body=b"", kind="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self.local():
            self.reply(403)
        elif self.path == "/state":
            self.reply(200, json.dumps(snapshot()).encode(), "application/json")
        else:
            self.reply(404)

    def do_POST(self):
        if not self.local() or self.path not in ("/hook/claude", "/hook/chatgpt") or not self.headers.get(MARK):
            return self.reply(403)
        try:
            event = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
            if isinstance(event, dict):
                handle(event, source=self.path.split("/")[-1])
            self.reply(204)
        except ValueError:
            self.reply(400)

    def log_message(self, *args):
        pass


def load_settings(path):
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as f:
        raw = f.read()
    try:
        data = json.loads(raw) if raw.strip() else {}
        if not isinstance(data, dict) or not isinstance(data.get("hooks", {}), dict):
            raise ValueError("unexpected structure")
        return data
    except ValueError as err:
        sys.exit("%s could not be read (%s). Nothing was changed." % (path, err))


def save_settings(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    target = os.path.realpath(path)  # keep a symlinked dotfile a symlink
    if os.path.exists(target):
        backup = path + ".agentboard-" + time.strftime("%Y%m%d-%H%M%S")
        shutil.copy2(target, backup)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    if os.path.exists(target):
        shutil.copymode(target, tmp)
    os.replace(tmp, target)


def without_ours(data):
    hooks = data.get("hooks", {})
    for ev in list(hooks):
        groups = []
        for g in hooks[ev]:
            mine = [h for h in g.get("hooks", []) if MARK in str(h.get("command", ""))]
            if mine:
                g = dict(g, hooks=[h for h in g["hooks"] if h not in mine])
                if not g["hooks"]:
                    continue
            groups.append(g)
        if groups:
            hooks[ev] = groups
        else:
            del hooks[ev]
    if not hooks:
        data.pop("hooks", None)
    return data


def targets(only=()):
    if not only or "claude" in only:
        yield "claude", CLAUDE, EVENTS
    if (not only or "chatgpt" in only) and os.path.isdir(os.path.dirname(CODEX)):
        yield "chatgpt", CODEX, CODEX_EVENTS


def install(only=()):
    # Read both files before changing either, so a bad one changes nothing.
    plans = [(src, path, evs, load_settings(path)) for src, path, evs in targets(only)]
    for src, path, events, data in plans:
        before = json.dumps(data, sort_keys=True)
        data = without_ours(data)
        hooks = data.setdefault("hooks", {})
        for ev in events:
            hooks.setdefault(ev, []).append(
                {"hooks": [{"type": "command", "command": hook_cmd(src), "timeout": 3}]})
        if json.dumps(data, sort_keys=True) != before:
            save_settings(path, data)
    print("INSTALLED " + " ".join(p[0] for p in plans))


def uninstall(only=()):
    for src, path, _ in targets(only):
        if os.path.exists(path):
            save_settings(path, without_ours(load_settings(path)))
    print("REMOVED")


def status():
    found = {"claude": None, "chatgpt": None}  # None: the app has no settings folder here
    for src, path, _ in targets():
        found[src] = MARK in json.dumps(load_settings(path).get("hooks", {}))
    print(json.dumps(found))


def serve():
    try:
        server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    except OSError:
        sys.exit("PORT_IN_USE")
    os.makedirs(DATA, exist_ok=True)
    load_today()
    print("READY", flush=True)

    parent = os.getppid()

    def beat():
        while True:
            if os.getppid() != parent:  # Agentboard is gone, so stop listening
                os._exit(0)
            write_state()
            time.sleep(2)
    threading.Thread(target=beat, daemon=True).start()
    server.serve_forever()


if __name__ == "__main__":
    actions = {"install": install, "uninstall": uninstall, "serve": serve, "status": status}
    name, only = (sys.argv[1] if len(sys.argv) > 1 else ""), sys.argv[2:]
    if name not in actions or set(only) - {"claude", "chatgpt"} or \
            (only and name not in ("install", "uninstall")):
        sys.exit(__doc__)
    actions[name](only) if only else actions[name]()
