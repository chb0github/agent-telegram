---
name: telegram
description: >-
  Primary mode of 2-way communication with the user when they are away. On this Windows
  workstation, route `tg` through christian-dev over SSH for notifications, interactive Approve/Deny confirmations,
  and free-text questions. Each agent session gets its own isolated Forum Topic thread
  in Telegram. Notify only when the user has been away for at least two minutes
  and needs to answer a question, approve an action, or resolve a blocker.
---

# Telegram 2-Way Agent Communication (`tg`)

**Telegram is an attention channel when the user is away.** Send a Telegram
notification only when BOTH conditions hold: the user has been away or has not
answered for at least two minutes, AND the agent needs the user's attention
(such as a pending question, approval, or actionable blocker). Current chat
activity means the user is present. Use chat for routine progress, monitoring
results, and completion summaries; elapsed time alone does not justify Telegram.
This preference applies across agents and projects. An explicit request to send
a particular Telegram message or perform a Telegram test authorizes that message.

Background watchers must record results locally unless the attention conditions
can actually be established; do not send unconditional found/error/completion
notifications. Silence is never approval.

Use the `tg` CLI (`~/.local/bin/tg`) to communicate with the user over Telegram from any agent or session. Each session automatically gets its own isolated **Forum Topic** thread in the user's Telegram group, and multiple concurrent sessions can wait on approvals/questions safely without colliding.

## Windows route through christian-dev

The Windows workstation cannot reach Telegram directly. Run every command through
the installed `tg.cmd` launcher, which invokes [scripts/tg_ssh.py](scripts/tg_ssh.py).
For an explicit PowerShell invocation:

```powershell
python "$env:USERPROFILE/agent-telegram/scripts/tg_ssh.py" notify --session ist-a1b2 --title "IST session" "Connected through christian-dev"
```

The helper executes `~/agent-telegram/bin/tg` on `christian-dev`. It reads the local
`~/.netrc` (or `_netrc`) and `~/.config/tg/config.json`, and transmits configuration
and CLI arguments over encrypted SSH stdin. Credentials are not put in command
arguments, logs, or remote credential files. Session topics, inboxes, responses,
offsets, and polling locks are stored on the Linux host under `~/.cache/tg`.
Use this same route for notify, approve, ask, wait, inbox, and close.

The SSH alias has an interactive RemoteCommand, TTY request, and port forwards.
The helper overrides these with `-T -o RemoteCommand=none -o ClearAllForwardings=yes`,
uses BatchMode, and bounds connection setup. Do not remove those overrides or
run a separate Windows API poller for this bot. No separate daemon is required:
wait, ask, and approve poll under the shared remote lock. The helper also supports
the host's Python 3.9 by postponing the upstream script's type annotations.

If SSH fails, report the failure; do not silently switch to direct Windows API
access. A lost connection after a send has an uncertain outcome: inspect the
topic before repeating a notification or question.

## Session Isolation

### Persistent Codex service

For an explicitly requested unattended responder, use
[the Codex service guide](docs/codex-service.md). Manage it with
`telegram-codex Start`, `telegram-codex Status`, and `telegram-codex Stop`.
An active service owns its topic. Do not start another `tg wait` or daemon for
that topic, drain its inbox, or close it when the desktop chat ends.

The service checks every 15 seconds by day, hourly after 17:00, and never from
midnight to 06:00 Pacific. A received message resets its delay to 5 seconds;
empty checks double the base up to the applicable idle interval. Active delays
include ±20% random jitter, bounded by 5 seconds and the idle cap. Each sampled
delay is persisted; reaching the cap restores fixed idle polling. Quiet hours
take precedence. Direct replies to requests received in its topic are authorized
communication and do not require the separate away-notification conditions.

Always pass a unique `--session` (e.g., your conversation ID or `<repo>-<short_id>`) and optional `--title` so your session has its own dedicated topic thread:

```bash
export TG_SESSION="cc_sms-a1b2"
```

## Commands

### 1. Send a one-way notification
```bash
tg notify --session "$TG_SESSION" --title "cc_sms: SMS setup" "Build finished and all 42 tests passed."
```

### 2. Request 2-way Approve / Deny confirmation
Sends inline **✅ Approve** and **❌ Deny** buttons in the session's topic and waits for the user's tap:
```bash
tg approve --session "$TG_SESSION" "Deploy v2.3.1 to production?" --timeout 300
```
- **Exit code `0`** (`approve`): Approved
- **Exit code `1`** (`deny`): Denied
- **Exit code `2`** (`timeout`): No response within timeout

### 3. Ask a free-text question
Posts a question in the session's topic and prints the user's reply to stdout (any message the user sends in that topic thread is routed directly to this session):
```bash
ANSWER=$(tg ask --session "$TG_SESSION" "Which branch should I merge into?" --timeout 300)
```
- **Exit code `0`**: Prints the user's reply
- **Exit code `2`**: Timed out

### 4. Always listen for unprompted messages from the user
A background `tg daemon` continuously captures any unprompted messages the user types in your session's topic into `~/.cache/tg/inbox/`.
- **Always keep a background listener armed** whenever a session has an active Telegram topic:
  ```bash
  tg wait --session "$TG_SESSION"
  ```
  Run this through the SSH helper as a background tool task and **re-arm `tg wait`**
  after handling each message. Check the background task output while working.
  Automatic wake-up depends on the agent harness; a detached process alone does
  not guarantee a new agent turn. Use bounded waits when the harness requires
  polling, and re-arm after timeouts while the topic remains active.
- **Check unread messages (non-blocking):**
  ```bash
  tg inbox --session "$TG_SESSION"
  ```

### 5. Send a final message and close the topic when the session ends
When a final Telegram message meets the attention conditions above, send it before
closing the topic. Otherwise provide the summary in chat and close any existing
topic without an extra notification:
```bash
tg notify --session "$TG_SESSION" "Session complete: <brief summary of what was done>."
tg close --session "$TG_SESSION"
```

Finish or stop the session's pending wait before leaving; do not leave an orphaned
listener after closing its topic.

## Guidelines
- Keep messages concise with key context (action, repo/target).
- Use `--session` (or `TG_SESSION`) consistently throughout a session so all messages stay in one isolated topic.
- Never print or log the Telegram bot token from `~/.netrc`.
