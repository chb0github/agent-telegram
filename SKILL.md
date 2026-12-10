---
name: telegram
description: >-
  Primary mode of 2-way communication with the user when they are away. Use the local
  `tg` CLI (backed by ~/.netrc) for notifications, interactive Approve/Deny confirmations,
  and free-text questions. Each agent session gets its own isolated Forum Topic thread
  in Telegram. Always use this when running unattended/long-running tasks, when blocked
  waiting on the user, or when requesting remote approval before risky actions.
---

# Telegram 2-Way Agent Communication (`tg`)

**Telegram is the user's primary mode of communication when they are away.** Whenever you are running unattended, executing a long-running task, need remote approval for a risky action, or are blocked waiting on a decision while the user is not at the keyboard, reach out via `tg`.

Use the `tg` CLI (`~/.local/bin/tg`) to communicate with the user over Telegram from any agent or session. Each session automatically gets its own isolated **Forum Topic** thread in the user's Telegram group, and multiple concurrent sessions can wait on approvals/questions safely without colliding.

## Session Isolation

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
  Run this as a background task so you are automatically woken up the moment the user sends an unprompted message in Telegram—and **re-arm `tg wait`** after handling each message so you stay continuously listening.
- **Check unread messages (non-blocking):**
  ```bash
  tg inbox --session "$TG_SESSION"
  ```

### 5. Send a final message and close the topic when the session ends
Always send one final wrap-up/summary message into the thread before ending the session, then close the topic:
```bash
tg notify --session "$TG_SESSION" "Session complete: <brief summary of what was done>."
tg close --session "$TG_SESSION"
```

## Guidelines
- Keep messages concise with key context (action, repo/target).
- Use `--session` (or `TG_SESSION`) consistently throughout a session so all messages stay in one isolated topic.
- Never print or log the Telegram bot token from `~/.netrc`.
