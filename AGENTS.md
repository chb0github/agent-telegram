# AGENTS.md — `agent-telegram` (`tg`)

Instructions for AI coding agents installing or using `agent-telegram`.

## Corporate Network & Security Notice
> **Warning:** `tg` makes outbound HTTPS requests to `api.telegram.org` (including optional long-polling via `tg daemon`). On corporate or managed machines, this traffic and background polling activity **may be detected, blocked, or alerted on by corporate firewalls, proxies, DLP, or EDR systems**.
>
> Before installing or enabling `tg` on a machine, **inform the user of this risk** and use it judiciously — only on personal machines or environments where outbound Telegram API access is explicitly permitted.

## Onboarding Steps
1. **Confirm environment:** Check the OS (macOS, Linux, or Windows) and confirm with the user that Telegram API access is appropriate on this machine.
2. **Install CLI & skill:**
   - **macOS / Linux:** `git clone https://github.com/chb0github/agent-telegram.git ~/agent-telegram && cd ~/agent-telegram && ./install`
   - **Windows (PowerShell):** `git clone https://github.com/chb0github/agent-telegram.git "$env:USERPROFILE\agent-telegram"; cd "$env:USERPROFILE\agent-telegram"; .\install.ps1`
3. **Verify credentials (never print or log the bot token):**
   - Check `~/.netrc` (macOS/Linux) or `%USERPROFILE%\_netrc` / `~/.netrc` (Windows) for `machine api.telegram.org`.
   - If missing, ask the user for their numeric Telegram `user_id` and `bot_token` and write the entry (`chmod 600 ~/.netrc` on POSIX).
4. **Verify Forum Group config:**
   - Check `~/.config/tg/config.json`. If missing, ask the user for `group_chat_id` (or skip for DM-only) and `allowed_user_id`.
5. **Follow `SKILL.md`:**
   - Open an isolated Forum Topic with a unique `--session <machine-or-repo>-<4-char-id>` and `--title` via `tg notify`.
   - Arm `tg wait --session <id>` in the background and re-arm after each incoming message.
   - Send a final summary and run `tg close --session <id>` when finished.
