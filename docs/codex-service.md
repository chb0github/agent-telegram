# Telegram Codex service on Windows

The bridge runs an authenticated Codex app server in the background. Telegram is
the conversation interface; the app server runs the agent and its configured
tools. Each configured topic has its own saved Codex conversation.

```mermaid
flowchart LR
    User[You in Telegram] --> SSH[Telegram transport through SSH]
    SSH --> Bridge[Windows background bridge]
    Bridge --> Codex[Codex app server]
    Codex --> Tools[Configured tools and workspace]
    Codex --> Bridge
    Bridge --> SSH
    SSH --> User
```

The app server uses private standard input/output. It exposes no listening port.
The installed authenticated PowerShell launcher selects the model and provider;
the bridge does not copy credentials or change the global Codex configuration.
See the [official Codex app-server documentation](https://developers.openai.com/codex/app-server).

## Requirements and installation

- Windows with PowerShell 7 and Python.
- A working authenticated `codex.ps1` launcher and configured tools.
- The existing `tg_ssh.py` transport, SSH alias `christian-dev`, and a remote
  `~/agent-telegram/bin/tg` installation.
- Local Telegram configuration and credentials, and an existing forum topic.

Run from an environment with your intended account and workspace selected:

```powershell
./scripts/Install-TelegramCodex.ps1 -Session my-session -TopicId 123 `
    -WorkingDirectory C:/work/my-project -EnableAutoStart
telegram-codex Start
telegram-codex Status
telegram-codex Stop
```

Supply `-CodexLauncher` if your authenticated PowerShell launcher is elsewhere.
The installer records only account-selection environment variables, never tokens.
It installs a user-scoped command and logon startup, using a Startup shortcut if
the current user cannot register a scheduled task. No administrator permissions
are required. The supervisor restarts failed runs with bounded backoff.

Windows must stay awake and signed in, and the SSH host must be reachable.
Closing the desktop chat does not stop the bridge. Signing out or shutting down
Windows does. `Stop` persists across logon; use `Start` to enable it again.
An expired account session still requires the normal local authentication flow.

## Polling schedule

Times follow the Windows **Pacific Standard Time** zone, including daylight saving.

| Local time | Idle polling |
| --- | --- |
| 06:00–17:00 | Every 15 seconds |
| 17:00–00:00 | Every hour |
| 00:00–06:00 | Off |

A newly received message resets the base delay to **5 seconds**. Empty polls
double the base: **5, 10, 20, 40, 80, 160…**, capped at the applicable idle interval.
During this active backoff, each delay gets random **±20% jitter**, bounded below
by 5 seconds and above by the idle cap. For example, a 10-second base waits
8–12 seconds, and a 40-second base waits 32–48 seconds in the evening.
The base doubles independently of the random delay. Another message resets it.
Once the base reaches the idle cap, polling returns to the fixed idle schedule.
Quiet hours always override activity.
The last attempt, base, and sampled delay survive restarts, so restarting cannot bypass the
hourly limit. Failed attempts also back off. Polling does not invoke a model;
ordinary user requests do.

Do not run an extra `tg wait`, `tg daemon`, or other poller for this bot while
depending on this schedule. The service schedule controls this bridge, not other
independent Telegram clients. Incoming messages are text-only.

## Actions and approvals

Codex uses the configured workspace and tools with `workspace-write` and
`on-request` approvals. These do not promise that every write requires approval;
the runtime, tool configuration, and user instructions determine when it asks.
The bridge routes supported command, file-change, and permission approval
requests back to the topic.

| Telegram command | Meaning |
| --- | --- |
| `/status` | Show the current state, workspace, and selected model |
| `/cancel` | Interrupt the active request when the message is received |
| `/approve CODE` | Approve that exact pending action once |
| `/deny CODE` | Decline that pending action |
| `/answer CODE text` | Answer a pending question |

Approval codes are one-time and expire. The deadline allows for the next idle
poll, including overnight quiet hours. Silence never grants permission. Secret
input and connector-specific interactive setup must be completed locally.
Even `/cancel` waits for the next permitted poll.

The SSH transport filters both the configured chat and user. The bridge only
consumes its configured topic. It persists incoming messages before acknowledging
them. Each request is submitted once; interrupted or uncertain action outcomes
are marked for inspection rather than replayed automatically.

## State and verification

Private runtime files live in `%LOCALAPPDATA%/Ensco/TelegramCodex`, restricted to
the current user and SYSTEM. `state.json` holds the conversation ID, message queue,
and response text; `status.json` holds health and the next poll time. `events.log`
contains event labels, not prompts or tokens. `last-error.txt` contains the last
local exception. These files are outside the Git repository.

```powershell
./scripts/Test-TelegramCodex.ps1
```

The offline checks cover schedule boundaries, daylight-saving transitions,
activity backoff, jitter bounds and persistence, quiet-hour precedence, script syntax, and cross-chat filtering.
Also perform an authenticated app-server request and an end-to-end topic check
when installing. A successful model answer alone does not prove every connector
has valid credentials.
