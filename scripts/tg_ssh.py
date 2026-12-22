"""Run tg on christian-dev; pass local configuration over SSH stdin."""

import json
import netrc
import os
from pathlib import Path
import shlex
import subprocess
import sys


REMOTE_RUNNER = r"""
import __future__, json, os, pathlib, sys
payload = json.load(sys.stdin)
cfg = payload["config"]
token = cfg["token"]
class RedactedStream:
    def __init__(self, stream):
        self.stream = stream
    def write(self, text):
        return self.stream.write(text.replace(token, "[REDACTED]"))
    def flush(self):
        return self.stream.flush()
sys.stdout = RedactedStream(sys.stdout)
sys.stderr = RedactedStream(sys.stderr)
os.umask(0o077)
path = pathlib.Path.home() / "agent-telegram/bin/tg"
namespace = {"__name__": "tg_remote", "__file__": str(path)}
try:
    # Postponed annotations support the server's Python 3.9.
    exec(compile(path.read_text(), str(path), "exec",
                 flags=__future__.annotations.compiler_flag), namespace)
    namespace["load_config"] = lambda: cfg
    original_process_updates = namespace["process_updates"]
    def scoped_updates(config, updates, offset):
        accepted = []
        for update in updates:
            message = update.get("message") or update.get("callback_query", {}).get("message", {})
            if str(message.get("chat", {}).get("id")) == str(config["target_chat_id"]):
                accepted.append(update)
        next_offset = original_process_updates(config, accepted, offset)
        if updates:
            next_offset = max(next_offset, max(u["update_id"] for u in updates) + 1)
            namespace["write_offset"](next_offset)
        return next_offset
    namespace["process_updates"] = scoped_updates
    if payload["args"] and payload["args"][0] in ("bridge-peek", "bridge-ack"):
        args = payload["args"]
        session = args[args.index("--session") + 1]
        thread = namespace["get_thread_id"](session)
        if thread is None:
            raise ValueError("Bridge requires an existing forum topic.")
        if args[0] == "bridge-peek":
            if "--cached-only" not in args:
                namespace["poll_once"](cfg, poll_timeout=0)
            print(json.dumps(namespace["drain_inbox"](thread, peek=True)))
        else:
            ids = set(json.loads(args[args.index("--ids") + 1]))
            path = namespace["inbox_path"](thread)
            if path.exists():
                with open(path, "r+") as inbox:
                    namespace["fcntl"].flock(inbox, namespace["fcntl"].LOCK_EX)
                    lines = inbox.readlines()
                    kept = [line for line in lines
                            if json.loads(line).get("update_id") not in ids]
                    inbox.seek(0)
                    inbox.writelines(kept)
                    inbox.truncate()
                    namespace["fcntl"].flock(inbox, namespace["fcntl"].LOCK_UN)
            print(json.dumps({"acknowledged": sorted(ids)}))
        sys.exit(0)
    sys.argv = ["tg"] + payload["args"]
    namespace["main"]()
except Exception as exc:
    print("tg remote error: " + str(exc), file=sys.stderr)
    sys.exit(1)
"""


def main():
    home = Path.home()
    auth = None
    for name in (".netrc", "_netrc"):
        path = home / name
        if path.exists():
            try:
                auth = netrc.netrc(str(path)).authenticators("api.telegram.org")
            except (OSError, netrc.NetrcParseError):
                continue
            if auth:
                break
    if not auth or not auth[0] or not auth[2]:
        sys.exit("Missing local api.telegram.org netrc credentials.")
    try:
        config = json.loads(
            (home / ".config/tg/config.json").read_text(encoding="utf-8-sig")
        )
        group = config["group_chat_id"]
        if not isinstance(group, int) or group >= 0:
            raise ValueError()
        allowed = int(config.get("allowed_user_id") or auth[0])
    except (OSError, ValueError, KeyError):
        sys.exit("Invalid local tg configuration: need group_chat_id and user ID.")
    args = sys.argv[1:]
    if args and args[0] not in ("daemon", "-h", "--help") and "--session" not in args:
        args += ["--session", os.environ.get("TG_SESSION") or Path.cwd().name]
    payload = {
        "args": args,
        "config": {
            "token": auth[2],
            "target_chat_id": group,
            "is_forum": True,
            "allowed_user_id": str(allowed),
        },
    }
    command = [
        "ssh", "-T", "-o", "RemoteCommand=none",
        "-o", "ClearAllForwardings=yes", "-o", "BatchMode=yes",
        "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=3", "-o", "LogLevel=ERROR",
        "christian-dev", "python3 -u -c " + shlex.quote(REMOTE_RUNNER),
    ]
    # The token is never a command-line argument or remote file.
    try:
        result = subprocess.run(
            command, input=json.dumps(payload), encoding="utf-8",
        )
    except OSError as exc:
        sys.exit("Could not start SSH: " + type(exc).__name__)
    sys.exit(result.returncode)


if __name__ == "__main__":
    main()
