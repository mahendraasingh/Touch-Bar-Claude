# Touchbar Claude

A little Claude guy on your MacBook Touch Bar that shows what Claude Code is doing!

<img width="900" alt="image" src="https://github.com/user-attachments/assets/f6561446-86c8-4908-834e-499452944474" />

<br>

## What it shows (╭ರ_•́)

### Several sessions: a button for each

With two or more Claude Code sessions, the bar shows a session button for each one, so you can see which needs you. To turn this off, untick **Show session buttons** in the menu bar icon.

<img width="1004" alt="Touch Bar with five session buttons: login bug asking for permission, dark mode finished, billing and API docs working, website idle" src="docs/images/chips-needs-you.png" />

<img width="1004" alt="Touch Bar with four session buttons: dark mode finished, billing, API docs and login bug working" src="docs/images/chips-working.png" />

| Session button | Means |
|---|---|
| Orange | Asking for permission, and for how long |
| Green | Finished, your turn. Once you tap it, it turns grey and moves behind the working ones |
| Spinner | Working |
| Grey ring | Idle |

Session buttons are sorted by who needs you most. Each shows the session's name (the one in `claude agents` and the tab title), else its git branch or project. If they don't all fit, the row fades at the edge: drag it sideways to see the rest.

### One session

With one session, the bar shows what it's doing in words:

#### Ready

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 11 59 PM" src="https://github.com/user-attachments/assets/058f16f5-76c1-4f45-9292-b77e7c42cda8" />

<br>

#### Building

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 16 PM" src="https://github.com/user-attachments/assets/f3cc5c26-6fd3-4e77-859f-e0691de239e5" />

<br>

#### Needs you

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 14 10 PM" src="https://github.com/user-attachments/assets/0b59dc49-53f1-4e6f-96f6-c5e7075de15d" />

<br>

#### Done

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 22 PM" src="https://github.com/user-attachments/assets/a2861c89-4eed-4410-bb4d-6cda91e292b5" />

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 19 PM" src="https://github.com/user-attachments/assets/7c75d239-2dea-45ea-bd3e-bbdf167442d4" />

<br>
<br>

## Tap and hold (｡- .•)

- **Tap a session button** (or the mascot) to jump to that session: its Terminal tab, or its chat in the Claude app.
- **Hold a session button** (or the mascot) to see its details. Hold again to close them.

<img width="1004" alt="Touch Bar showing the held billing session button, then its details: model, context, 5-hour and weekly usage, project and branch" src="docs/images/chip-details.png" />

### S

#### Claude app

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-30 at 1 19 04 AM" src="https://github.com/user-attachments/assets/8e0b7f41-957c-474d-b4ed-5280b057588b" />

<br>

#### Terminal

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-30 at 1 20 00 AM" src="https://github.com/user-attachments/assets/5912ab0d-c8c7-4812-9372-39adf184c05e" />

<br>

### Jumping to a session

- **Terminal:** opens the session's tab (for background sessions, its `claude agents` tab).
- **Claude app:** opens the session's chat.
- **Other apps** (iTerm, VS Code): the app comes forward.

The first tap asks whether Touchbar Claude may control Terminal: click **Allow**. You can change it later in System Settings → Privacy & Security → Automation. To check it:

```bash
~/touchbar-claude/install.sh --check
```

<br>

### Why can't I see my usage limits? (≖_≖ )

Claude Code only shares them in Terminal, and only with a Claude subscription (not API keys). They're hidden when they might be out of date, so if they're missing, send a message in that session and hold its session button again.

Using your own status line? See [Already have a status line?](#already-have-a-status-line)

<br>

## Install („• ֊ •„)

You need a MacBook Pro with a Touch Bar, and Apple's Command Line Tools to build it (if they're missing, the installer tells you how to get them).

Paste this into Terminal:

```bash
git clone https://github.com/nokzon/touchbar-claude.git ~/touchbar-claude && ~/touchbar-claude/install.sh --login
```

That builds the app, adds its Claude Code hooks, and starts it now and whenever you log in (leave off `--login` to start it yourself). Sessions already open show up after their next prompt.

### Already have a status line?

If it's a shell script, run `./install.sh` in Terminal and type `y` when it asks to add a line to it. That way the context limit and usage still show on the Touch Bar. It keeps a backup, and `./install.sh --uninstall` takes the line out again.

To add it yourself, put this near the top of your status line script:

```bash
input=$(cat)
[ -x "$HOME/.claude/claudebar/claudebar-statusline.sh" ] && printf '%s' "$input" | "$HOME/.claude/claudebar/claudebar-statusline.sh"
```

If your script already has a line like `input=$(cat)`, add only the second line below it, using your own variable name.

Thanks to [@TheIrrelevant](https://github.com/TheIrrelevant) for the tip!

<br>

## Everyday use (๑'ᵕ'๑)⸝*

You only need to install once. After that:

- **Start it** (if you didn't use `--login`): `open ~/touchbar-claude/build/Touchbar\ Claude.app`
- **Preview an animation:** menu bar icon → Preview animation
- **Stop it:** menu bar icon → Quit Touchbar Claude
- **Check it may switch Terminal tabs:** `~/touchbar-claude/install.sh --check`
- **After changing the code:** `~/touchbar-claude/install.sh` rebuilds and restarts it

<br>

<img width="307" height="233" alt="image" src="https://github.com/user-attachments/assets/55aa0922-937b-41c1-bb30-450b2f58749b" />

<br>

## Updating 〜⁠(⁠꒪⁠꒳⁠꒪⁠)⁠〜

Touchbar Claude doesn't update itself. To get the latest version:

```bash
~/touchbar-claude/install.sh --update
```

That gets the latest version, rebuilds and restarts it.

To hear about new versions, click **Watch → Custom → Releases** at the top of the GitHub page.

<br>

## Uninstall (•́ ᴖ •̀)

```bash
~/touchbar-claude/install.sh --uninstall && rm -rf ~/touchbar-claude
```

That removes its hooks, files and start-at-login, then deletes the app. Your own hooks and status line stay, and your settings from before the last install are in `~/.claude/settings.json.claudebar-backup`.

<br>
