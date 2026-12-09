# agent-telegram (`tg`)

2-way Telegram communication for AI coding agents (**Antigravity**, **Claude Code**, **Codex**).

- **Isolated Forum Topics per session:** Each agent session gets its own dedicated topic thread in a private Telegram group.
- **2-way approvals & questions:** Inline `✅ Approve` / `❌ Deny` buttons (`tg approve`) and free-text replies (`tg ask`).
- **Always-on unprompted input:** Background `tg daemon` routes any message you type in a session's topic to that agent (`tg wait` / `tg inbox`), so you can steer agents from your phone anytime.
- **Zero external dependencies:** Pure Python 3 stdlib, credentials stored in `~/.netrc`.

## Quick Start

### 1. Create a Telegram Bot
1. Message **`@BotFather`** in Telegram and run `/newbot`.
2. Copy the bot token.
3. Open a DM with your new bot and tap **Start** (or send `"hi"`).
4. Get your numeric `user_id`:
   ```bash
   curl -s "https://api.telegram.org/bot<TOKEN>/getUpdates" | jq '.result[0].message.from.id'
   ```

### 2. Add Credentials to `~/.netrc`
```text
machine api.telegram.org
  login <your_user_id>
  password <your_bot_token>
```
```bash
chmod 600 ~/.netrc
```

### 3. (Recommended) Create a Topics Group for Isolated Sessions
1. Create a private Telegram group (e.g., `Agent Sessions`) and add your bot.
2. Enable **Topics** in **Group Info → Edit → Topics**.
3. Promote your bot to **Admin** with **Manage Topics** enabled.
4. Grab the supergroup `chat_id` (a negative `-100...` number) from `getUpdates` and save `~/.config/tg/config.json`:
   ```json
   {
     "group_chat_id": -1001234567890,
     "allowed_user_id": 123456789
   }
   ```
   *(If you skip this step, `tg` falls back to your 1-on-1 DM chat.)*

### 4. Install
```bash
./install
```
This:
- Symlinks `bin/tg` → `~/.local/bin/tg`
- Symlinks the skill into Antigravity, Claude, and Codex skill directories (whichever exist)
- Installs and starts the macOS `launchd` background daemon (`tg daemon`)

## CLI Usage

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
