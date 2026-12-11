# ClaudeTeamHop

A macOS menu bar app (with a CLI) for people who belong to several Claude teams.

- Sits at the right end of the menu bar (so the notch does not hide it on a crowded bar; ⌘-drag
  it elsewhere and it stays there) and shows the current team's initials with its 5-hour and
  weekly usage, e.g. `CE1 7%·2%`. Set `"short"` on a team in the config to pick other letters.
- Shows the 5-hour and weekly usage of every team, which core connectors each team is missing
  (marking the ones the team has not opened to you), and the team it would move to next.
- Switches Claude Desktop through its own account menu (no restart), confirming Desktop's
  "Switch organization" prompt, then moves Claude in Chrome to the same team (it follows
  claude.ai in the same Chrome profile).
- Before a switch, copies Desktop's Code sessions, their archive state and deletions into the
  target team, because Desktop keeps a separate session list per team.
- Switches automatically when the current team reaches 90% of its 5-hour limit or 95% of its
  weekly limit, after a 60-second notice that can be cancelled from the menu.
- If the new team needs a fresh sign-in ("Sign in again to continue"), says so and waits up to
  10 minutes for it.
- After a switch, sessions it interrupted (or whose background tasks it stopped, or that were
  stuck on a usage limit) get a message typed into their prompt box asking them to continue,
  restart local services and monitors, and check whether their artifacts need republishing.
  It checks each message reached the session's transcript. (Messages sent from another
  session are not used: a session in a different permission mode holds or refuses them.)
- Points out connectors the new team has not signed in yet and opens the connector page.

## Install

```bash
./scripts/build-app.sh
open ~/Applications/ClaudeTeamHop.app
```

The script signs with your Apple Development identity when there is one, so the keychain
"Always Allow" and the Accessibility grant survive rebuilds.

First run: allow ClaudeTeamHop in System Settings → Privacy & Security → Accessibility, click
"Always Allow" when macOS asks for "Claude Safe Storage", and run "一次性准备" from the menu
once (it restarts Chrome one time to turn on the extension's follow mode).

On the first run it starts managing every team your account belongs to (the personal org is
left out). Edit `teams` and `ignoredTeams` in the config to change that.

## CLI

`~/.local/bin/claudeteamhop help` lists the commands (`usage`, `connectors`, `switch <team>`,
`sync-sessions <team>`, `relay-test <session>`, …).

## Files

- `~/.config/claudeteamhop/config.json` — teams, thresholds, ignored teams, core connectors
- `~/Library/Logs/ClaudeTeamHop/` — `claudeteamhop.log`, `last-switch.json`, `usage.json`, relay plans
- `~/Library/Application Support/ClaudeTeamHop/backups/` — copies of anything it overwrites
  (extension storage, session records, archive indexes)
