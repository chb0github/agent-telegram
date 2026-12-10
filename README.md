# agent-telegram (`tg`)

2-way Telegram communication for AI coding agents (**Antigravity**, **Claude Code**, **Codex**).

- **Isolated Forum Topics per session:** Each agent session gets its own dedicated topic thread in a private Telegram group.
- **2-way approvals & questions:** Inline `✅ Approve` / `❌ Deny` buttons (`tg approve`) and free-text replies (`tg ask`).
- **Always-on unprompted input:** Background `tg daemon` routes any message you type in a session's topic to that agent (`tg wait` / `tg inbox`), so you can steer agents from your phone anytime.
- **Zero external dependencies:** Pure Python 3 stdlib, credentials stored in `~/.netrc`.

---

## Setup Guide

### 1. Create a Telegram Bot
1. Open Telegram, message **`@BotFather`**, and send `/newbot`.
2. Choose a display name and a username ending in `bot`.
3. Copy the **Bot Token** `@BotFather` gives you.
4. Open a 1-on-1 DM with your new bot in Telegram and tap **Start** (or send `"hi"`).
5. Get your numeric `user_id`:
   ```bash
   export TOKEN="<your_bot_token>"
   curl -s "https://api.telegram.org/bot$TOKEN/getUpdates" | jq '.result[0].message.from.id'
   ```

### 2. Save Credentials in `~/.netrc`
Add this block to `~/.netrc`:
```text
machine api.telegram.org
  login <your_user_id>
  password <your_bot_token>
```
Lock down permissions:
```bash
chmod 600 ~/.netrc
```

### 3. Create a Topics Group (Isolated Thread per Session)
1. In Telegram, create a new private **Group** (e.g., `Agent Sessions`) and add your bot to it.
2. Open **Group Info → Edit → Topics** and toggle **Topics ON**.
3. Open **Group Info → Edit → Administrators**, promote your bot to **Admin**, and toggle **Manage Topics ON**.
4. In the group's top-right `⋯` menu, choose **View as Topics** so each session appears as its own thread.
5. Fetch the supergroup `chat_id` (a negative `-100...` number):
   ```bash
   curl -s "https://api.telegram.org/bot$TOKEN/getUpdates" | jq '[.result[] | (.my_chat_member // .message).chat | select(.type == "supergroup") | {id, title}] | unique'
   ```
6. Create `~/.config/tg/config.json`:
   ```json
   {
     "group_chat_id": -1001234567890,
     "allowed_user_id": 123456789
   }
   ```
   *(If you skip this step, `tg` falls back to your 1-on-1 DM chat.)*

### 4. Install CLI, Skill, and Background Daemon
```bash
git clone https://github.com/chb0github/agent-telegram.git
cd agent-telegram
./install
```
This:
- Symlinks `bin/tg` → `~/.local/bin/tg`
- Symlinks the skill into Antigravity (`~/.gemini/antigravity-cli/skills/telegram`), Claude (`~/.claude/skills/telegram`), and Codex (`~/.codex/skills/telegram`) if those directories exist
- On macOS, installs and starts the `launchd` background daemon (`com.agent-telegram.tg-daemon`, logs in `~/.cache/tg/daemon.log`)

Make sure `~/.local/bin` is in your `PATH`.

### 5. (Recommended) Add Always-On Agent Rules
Skills load on demand. To make **every** agent session automatically use Telegram when you're away, stay listening for unprompted messages, and send a final wrap-up message when done, add the snippet below to your global rules:

- **Antigravity:** `~/.gemini/config/rules/telegram.md` (with `trigger: always_on` frontmatter)
- **Claude Code:** `~/.claude/CLAUDE.md`
- **Codex:** `~/.codex/AGENTS.md`

```markdown
## Telegram Communication (`tg`)
- **Telegram (`~/.local/bin/tg`) is the user's primary mode of 2-way communication when away.**
- Use the `telegram` skill (`tg notify`, `tg approve`, `tg ask`) with a unique `--session <repo>-<short_id>` so each session stays in its own isolated Forum Topic.
- **Always stay listening:** Once a session has a Telegram topic, keep `tg wait --session <id>` running in the background so unprompted messages from the user in Telegram automatically wake you up, and re-arm `tg wait` after handling each message.
- **Session end:** Always send one final summary/closing message into the Telegram thread when the session ends (and close the topic with `tg close --session <id>`).
```

### 6. Verify It Works
```bash
# Test creating an isolated topic and sending a notification
tg notify --session test-01 --title "Test Session" "Hello from tg!" --json

# Check daemon log (macOS)
tail -n 20 ~/.cache/tg/daemon.log
```

---

## CLI Reference

```bash
export TG_SESSION="myrepo-a1b2"

# One-way notification (creates a new topic on first call)
tg notify --session "$TG_SESSION" --title "myrepo: Deploy" "Tests passed!"

# Interactive Approve / Deny (exit 0=approve, 1=deny, 2=timeout)
tg approve --session "$TG_SESSION" "Deploy v2.3.1 to production?"

# Ask a question and print the user's reply
ANSWER=$(tg ask --session "$TG_SESSION" "Which branch should I merge into?")

# Wait for an unprompted message from the user (great as a background task)
tg wait --session "$TG_SESSION"

# Check unread messages without blocking
tg inbox --session "$TG_SESSION"

# Archive/close the topic when done
tg close --session "$TG_SESSION"
```
