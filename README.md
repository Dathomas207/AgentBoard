# Agentboard

An always-on desk display for macOS. It shows what your coding agents are doing, which one is waiting for you, your calendar, your mail and your tasks. It fills an ultrawide strip screen such as the Corsair Xeneon Edge, and also works as an ordinary window.

![Agentboard with demo data](docs/screenshot.png)

## What it shows

- **Agents:** live Claude Code and Codex sessions on this Mac. A card turns yellow when one needs an answer, and the menu bar counts them.
- **Calendar:** every account in System Settings > Internet Accounts, on one timeline.
- **Mail from people:** the newest mail from every inbox in Apple Mail, with newsletters and bulk mail hidden.
- **Tasks:** add, edit and complete them. Agentboard finds open time and books it on your calendar when you say so.
- **What to do next:** an optional short briefing, written by your own Claude Code.

## Install

**Download:** get `Agentboard.dmg` from [Releases](https://github.com/Dathomas207/AgentBoard/releases), open it and drag Agentboard to Applications. The app isn't notarized by Apple yet, so macOS blocks it the first time. Open it once, then go to System Settings > Privacy & Security and click **Open Anyway**.

**Or build it yourself**, which avoids that step. You need macOS 14 or later and Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/Dathomas207/AgentBoard.git
cd AgentBoard
./install.sh
```

This builds the app, puts it in Applications and opens it.

Agentboard lives in the menu bar. Click its icon to see your agents, hide or show the board, pick the screen, open it at login, or quit.

## Connect things

1. Click **Connect** under Agents. Restart any agent sessions that are already open. In Codex, also run `/hooks` and approve the new hooks.
2. Open **Settings** and click **Connect** under Calendars and Mail. macOS asks for permission for each.
3. To add an account, use **Add an account** in Settings. Turn on Mail and Calendars for it.

To update, run `git pull && ./install.sh`. macOS may ask for calendar and mail access again after an update, because the app is rebuilt.

To remove it, run `./uninstall.sh`.

## Privacy

Everything stays on your Mac. There is no account, server or analytics.

- **Agents:** `app/agentfeed.py` adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, after backing each file up. The hooks send events to a small server that listens only on 127.0.0.1. It never approves or answers anything.
- **Mail:** only sender, subject, date and read status are used. Message headers are checked for bulk-mail markers. Message text is never read, and nothing is sent, moved or deleted.
- **Calendar:** Agentboard only adds, changes or removes the blocks for tasks you book.
- **Briefing:** pressing **Brief me** sends the names, subjects, tasks and agent activity on screen to Claude through your own Claude Code login. Nothing is sent unless you press it.

Tasks and settings are saved in `~/Library/Application Support/Agentboard`.

## Limits

- It sees agents that run on this Mac, not cloud sessions or ordinary chats.
- Mail and calendars come from the accounts set up on the Mac. Some company accounts need an administrator to allow Apple's apps.
- Mail has to stay open for new mail to show.

## How it is built

| Path | What it does |
| --- | --- |
| `app/main.swift` | The window, calendars, Mail, saved data and briefing |
| `app/agentfeed.py` | Agent hooks and the local feed (standard library only) |
| `web/` | The screen: plain HTML, CSS and JavaScript, no dependencies |
| `scripts/build.sh` | Builds `build/Agentboard.app` |

Work on the screen without building: run `python3 -m http.server -d web` and open `http://localhost:8000/#demo`.

Run the tests with `python3 tests/test_agentfeed.py`. GitHub builds the app and takes a screenshot on every push.

To support another agent, have it send the same JSON events to the feed. See `handle()` in `app/agentfeed.py`.

## License

MIT
