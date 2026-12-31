# ClaudeTeamHop

A macOS menu bar app (with a CLI) for people who belong to several Claude teams.

- Sits at the right end of the menu bar (so the notch does not hide it on a crowded bar; ⌘-drag
  it elsewhere and it stays there) and shows the current team's initials with how much of it
  is used, e.g. `CE1 7%`: the larger of the 5-hour window's usage and the week's (the fuller of
  the whole week and a model's own week; Fable has one). The ring in front of it shows the same
  number and fills as the team is used. The tooltip has each number. Every percent the app
  shows is usage, the same way round as Claude's own usage page.
  While a switch is due the title names the team it goes to, e.g. `→ CE2`. Set `"short"` on a
  team in the config to pick other letters.
- Clicking it opens a panel: what happens next and when, a timetable of the next 24 hours at
  the current pace (one line per change with its time: a free reset that keeps the team, a
  switch and the team it goes to, or a stretch with no team to switch to and when it ends; the
  first seven changes are listed and the rest counted), and every team with its role (当前 current, 下一个 next,
  可用 can be switched to, 等恢复 waiting for a limit to reset), a bar for each of its limits
  (the 5-hour window, the week, and the week of a model that has its own, such as Fable) with
  the percent used and the time that limit resets (`14:05` today, `明天 02:10`, `周五 12:00`;
  `未开始` for a 5-hour window that starts with the next use; pointing at a bar gives the date
  and how long until then), when a team that is waiting comes back, and the core connectors it is
  missing (marking the ones the team has not opened to you). The timetable follows the app's
  own rules at the threshold, so the team marked 下一个 is the one it switches to, which can be
  a team that is still waiting now and is back by then. At the bottom are two switches
  (automatic switching, start at login), a button that refreshes the usage, and the tools used
  now and then. Nothing is cut short: long names and lists wrap, and on a screen too short for
  the whole panel it scrolls. Click a team to switch to it
  (after a confirmation). The pace is measured from the last hour of usage readings, or taken
  as the window's average until there are enough. In the first minutes after a 5-hour reset or
  a switch, when there is neither, the pace measured just before (within the hour) goes on. The panel is ink on paper in light and dark
  mode; color is kept for how much of a limit is used (sage, ochre from 70%, clay from 90%).

  ![The panel, with made-up teams](docs/panel.png)
- Fable has a week of its own, apart from the 5 hours and the whole week that every model
  shares. With automatic switching on, the timetable counts in what the app does once no team
  has Fable left: it goes on with another model (Opus 5.6), switching between the teams whose 5
  hours and week have room (`切到 Team B，继续用 Opus 5.6`) and back to Fable where its week
  resets (`Team A 的 Fable 恢复，换回 Fable`). "No team to switch to" shows only when no team has
  room for Opus either. Below it the panel says until when that lasts at the current pace and
  lists every stretch on the other model with its teams (e.g. `Fable 用完时改用 Opus 5.6：能撑到
  19:55，还有 19 小时` and `要用 Opus 5.6 的时段：10:26–12:02 Team A；14:30–18:39 Team B、Team C`).
  Set `fallbackModel` in the config to name another model. `claudeteamhop forecast` prints the
  legs of the forecast, with Fable alone and with the other model.
- Once no team has room for Fable (none can be switched to, not even through a free reset),
  automatic switching goes on with Opus 5.6:
  - While the team in use still has room in its 5 hours and its whole week, it stays. Sessions
    that Fable's week stopped (Desktop's log says "your Fable limit") are moved to Opus 5.6 and
    told to go on. Each is tried once in half an hour.
  - When the team in use reaches 90% of its 5 hours or 95% of its week, the team switched to is
    the best one by those two limits alone, after the usual notice and wait. The sessions the
    switch cut off, or that a limit stopped, are moved to Opus 5.6 if they are on Fable or Fable
    stopped them, and then continued.
  - A later switch to a team with Fable left moves those sessions back to the model they were
    on, idle ones too. So does Fable's week resetting on the team in use (under 85% there
    again), with no switch: idle sessions only, and only after a minute with no key press or
    mouse move, since Desktop's window comes forward for it.
  - Only sessions this app moved are moved back (it keeps them in `moved-models.json`). A
    session you put on Opus 5.6 yourself is never touched, and one you put on another model
    by hand after the app moved it is dropped from the list.
  - While Desktop runs on Opus 5.6 because Fable is used up on the team in use, the menu bar
    shows that team's 5 hours or whole week, whichever reaches its switch threshold first at
    the current pace, not Fable's 100%. The tooltip says which.

  A model is changed the way a person changes it: the app types `/model claude-opus-5-6` into
  the session's prompt box (the id comes from `fallbackModel`) and waits for Desktop's log to show
  `LocalSessions.setModel` for it. Desktop keeps the model in the session's record, and the
  sessions copied to the next team keep it. A prompt box that already holds text is left
  alone, and a session whose model did not change is not told to go on on Fable.
  `claudeteamhop other-model` shows what would happen now, and `claudeteamhop model-test
  <session> <model>` changes one session's model the same way.
- The panel and the menu bar title speak Chinese or English: the 中 / EN switch next to the
  refresh button sets `language` in the config (`zh`, the default, or `en`). Logs,
  notifications and the command line stay in Chinese, and so do the progress lines of a
  switch and its detailed report (the English status line says how it ended). Times the
  forecast expects say so (`预计 13 分后切换`, "Expected switch in 13m"); a countdown that is
  announced does not.
- Switches Claude Desktop through its own account menu (no restart), confirming Desktop's
  "Switch organization" prompt, then moves Claude in Chrome to the same team (it follows
  claude.ai in the same Chrome profile).
- Keeps Claude in Chrome within reach of Desktop's sessions across a switch. Desktop reaches
  the extension over a connection it signs in once, with the team it is on at that moment,
  and keeps when it changes team; the extension has to be on that connection's team. Desktop
  signs a new connection in only when the old one drops (every 40 minutes to 4 hours) or after
  a restart. So when that connection is still on the old team, the switch restarts Desktop
  (a few seconds; the team change has cut every running turn already) and moves Chrome to the
  new team at once. When Desktop asks before quitting (running sessions, background commands
  or terminal tabs, unsaved work), it answers "Quit anyway". When the switch runs from a shell
  inside Desktop, or Desktop does not quit, there is no restart: Chrome then stays on the old
  team (sessions go on using it) and follows by itself once Desktop has reconnected.
  `claudeteamhop status` shows where the connection and the extension are.
- Before a switch, copies Desktop's Code sessions, their archive state and deletions into the
  target team, because Desktop keeps a separate session list per team.
- Switches automatically when the current team reaches 90% of its 5-hour limit or 95% of its
  weekly limit, after a 60-second notice that can be cancelled from the panel. A model's own
  weekly limit counts as a weekly limit: a team whose Fable week is used up is left even when
  its whole week is far from full, and a team is switched to only when both weeks have room.
  The teams are used evenly: the next one is the team that has used the least of its week.
  Among teams within 20 points of it, the one with the fewest core connectors missing is picked.
  When the team menu (in Desktop or in Chrome) closes before the target could be pressed (a
  click anywhere closes it), or opens without its list of teams, it is opened again, three
  times in all; only a list of teams without the target counts as the team not being there. A
  switch that still fails is tried again 2 minutes later. When Chrome alone did not follow, the
  claude.ai menu is tried once more at the end of the switch, before Chrome is restarted.
  Another menu that happens to be open inside Desktop (a page in the browser pane with a menu of
  its own, a session's menu) is not taken for the team menu and is left alone. The team menu is
  closed with its own button, never with a key press, which could land in the session in front.
  Turn it off with "自动切换" in the panel.
- An automatic switch waits for sessions that are in the middle of a turn: a switch cuts a
  running turn off, throws its work away and loses its queued messages. It looks again every
  15 seconds and switches once nothing is running, or after 10 minutes, or as soon as usage
  reaches 97%, whichever comes first. A session counts as mid-turn when its record holds an
  open turn, or when Claude Desktop's log shows a turn that started and has not ended. The
  log is what catches the turns a session starts by itself when one of its background
  commands finishes: those never appear in its record. A session the switch was waiting for
  counts as finished only once the log shows its turn ended; failing to read it as running is
  not taken as proof. What each decision rested on goes to the log ("判断依据：…").
  A session stopped at a permission prompt or a question
  is not waited for: its turn stays open until you answer, and nothing is in flight in it.
  A session that Desktop has only opened logs the start of a turn too, with nothing to do. Its
  transcript tells the two apart: with no request to the model since it was opened, it is not
  waited for.
  The notification and the panel name the sessions it is waiting for, and the panel can switch
  at once or cancel. If the wait runs out, the switch's report names the ones it cut. Set
  `idleWaitMinutes` (0 turns the wait off) and `noWaitAt` in the config.
- A team that reaches the threshold and holds a free limit reset ("Reset for free" on the
  Usage page) uses the reset first, after the same 60-second notice, and stays where it is: no
  session is interrupted and nothing moves. The reset is used only when it would bring the team
  back under the limits a team must meet to be switched to. It empties the 5-hour window and
  gives back what the model with its own weekly limit used of the week; it does not reset the
  whole week, so a team whose week is full for other reasons is switched instead. Each team
  has its own resets; `usage` and the panel show how many are left and what the threshold would
  do.
  claude.ai takes a reset only from its own pages (a request from this app is answered
  `ineligible`, reason `surface`), so the app uses it the way a person does: it opens Settings →
  Usage in Desktop from the app menu, presses "Reset for free" and the confirmation that
  follows, closes Settings and gives the front app back. That takes a few seconds, during which
  Desktop has the keyboard. A Usage page that does not show (Desktop reloads its window after a
  sign-in) is tried once more, and the confirmation's buttons are waited for, up to 12 seconds.
  A dialog that does not speak of resetting, or whose confirming
  button is not clear, is not confirmed: it is left with its own button (Cancel, Save for
  later). Settings is closed with its Close button. No Escape is sent anywhere: the key goes to
  whatever has the keyboard, which may be the session in front. Whether the reset happened is read from the
  team's usage afterwards; when it did not (no button, Settings closed twice, nothing changed),
  the team is switched as before. `reset-check` opens the same page and says whether the button
  is there, pressing nothing.
- When no team can be switched to as it is, a team at its limit that still holds a usable free
  reset is the fallback: the app switches there (same notice and wait) and uses that team's
  reset as soon as Desktop is on it, before the relay wakes the interrupted sessions. If that
  reset does not go through and only Fable's week is used up there, those on Fable are moved to
  the other model first, so they do not stop on Fable's limit again. `usage`
  and the panel show it as "备选" with the usage the reset should leave.
  With `useFreeReset: false` in the config the app leaves resets alone and the switch notice
  only says that one is there: use it by hand while the switch is announced or waiting, and the
  switch calls itself off once the usage has dropped.
  A reset cannot be taken back: with `TEAMHOP_RESET_REHEARSAL=1` in its environment the app
  goes through every step, presses no reset button and switches no team (an org id instead of
  `1` rehearses as if Desktop were on that team).
- If Desktop shows a prompt to sign in again to the new team ("Sign in again to continue"),
  says so and waits up to 10 minutes for it. Desktop's log calling the sign-in stale
  (`session_stale_relogin`) is not enough: Desktop often goes on with another credential and
  shows nothing, and the sessions there run. Once the prompt is clicked it waits for the
  sign-in itself, until Desktop's log shows the new token or that the login page was left.
- If Desktop puts up its "Approve Claude" window for the new team, it opens no session until you
  have pressed it. The app says so and waits up to 10 minutes; after that it keeps the
  "continue" messages (`held-relay.json`), also across a restart of the app, and sends them once
  you have approved, leaving out sessions you have continued yourself. Desktop closes the window
  after 10 minutes: press Approve in Desktop to open it again. The app never presses it for you.
- After a switch, sessions it interrupted (or whose background tasks it stopped, or that were
  stuck on a usage limit) get a message typed into their prompt box asking them to continue,
  restart local services and monitors, and check whether their artifacts need republishing.
  A session counts as interrupted when its record still shows a turn that was open when the
  switch landed. Sessions that were idle but had a timer set (a scheduled job, or the next
  round of a `/loop`) are opened with a message too: the switch stops their timers, and Claude
  Code brings them back only when the session opens. The message says not to set them up again. Messages you had sent it that were still waiting in its queue are lost with
  the turn, so they are added to the "continue" message.
  It checks each message reached the session's transcript.
  Opening a session brings Desktop to the front, where your typing would land in its prompt box,
  so before each one the app waits until you have not pressed a key for 3 seconds (60 seconds at
  most). A box that holds text is left alone, and a notification names the session. The message is
  kept, also across a restart of the app: open the session and empty its box, and it is sent a few
  seconds later, unless you have continued the session yourself.
- **Pages (artifacts) across teams.** A page belongs to the team it was published in; from
  another team it cannot be read, changed or commented on. ClaudeTeamHop keeps a list of the
  pages your sessions published and the team each one lives in (the team Desktop was on when
  the page was last published). The "continue" message uses it: for each of the session's
  pages it says whether the page is in this team, has a copy here to update, or should only be
  published again when it needs a change. When two teams are about as good to move to, the one
  that already holds more of the pages in use is picked. `claudeteamhop artifacts` shows the list. (Messages sent from another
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
"Always Allow" when macOS asks for "Claude Safe Storage", and run "一次性准备" from the panel
once (it restarts Chrome one time to turn on the extension's follow mode).

On the first run it starts managing every team your account belongs to (the personal org is
left out). Edit `teams` and `ignoredTeams` in the config to change that.

## What it touches

ClaudeTeamHop is unofficial and is not affiliated with Anthropic. It drives the apps' own
menus through Accessibility and reads undocumented claude.ai endpoints, so an app update can
break it, and you should check that this kind of automation fits the terms of your plan.

- **Your claude.ai sign-in.** It reads the session cookie from Claude Desktop's cookie store,
  decrypting it with the "Claude Safe Storage" item in your login keychain (macOS asks you
  first). The cookie is kept in memory, sent only to `https://claude.ai/api/…` in read-only
  requests (team list, usage, connector state), and never written to disk or to the log.
- **Accessibility.** It presses the team menu in Claude Desktop and on claude.ai in Chrome,
  confirms Desktop's "Switch organization" prompt, and types the "continue" message into the
  prompt box of sessions a switch interrupted. It skips a prompt box that already holds text.
- **Files it reads.** Claude Desktop's log and Code session records, Claude Code transcripts
  (to confirm a message arrived) and the Claude in Chrome extension's storage.
- **Files it writes.** Session records and archive indexes in the target team's folder, and,
  only in the one-time setup or when you force Chrome to a team, the extension's saved team.
  It copies what it overwrites to `~/Library/Application Support/ClaudeTeamHop/backups/` first.
  The extension backup holds the extension's sign-in data: delete old backups you do not need.
  It also keeps `~/Library/Application Support/ClaudeTeamHop/artifacts.json`: the addresses of
  the pages your sessions published, the team each belongs to, and when Desktop changed team.
- **Network.** claude.ai only. The one-time setup also runs `npm install` for one pinned
  package (`classic-level`, without install scripts) to read the extension's storage.
- **The log** (`~/Library/Logs/ClaudeTeamHop/`) records team names, session titles and, for
  every switch, what started it (automatic with the usage that triggered it, the panel, or the
  command line).

## CLI

`~/.local/bin/claudeteamhop help` lists the commands (`usage`, `connectors`, `switch <team>`,
`sync-sessions <team>`, `relay-missed`, …). `relay-missed` sends the "continue" message again
to sessions the last switch cut off that are still stopped, and to those whose latest turn
stopped on a usage limit (`--dry-run` only lists them).
`running` lists the sessions that are mid-turn right now, the ones an automatic switch waits
for, and separately the ones that only wait for your approval or answer.
A session the switch log missed can be named: `relay-missed local_…` (one that is mid-turn
again is left out). `panel-preview <png> --demo` draws the panel with made-up teams into a
picture (without `--demo`, with yours; `--dark` for dark mode).
`relay-missed --only local_…` sends to the named sessions alone.

`swift test` runs the unit tests.

## Files

- `~/.config/claudeteamhop/config.json` — teams, thresholds, how long to wait for running
  sessions, ignored teams, core connectors
- `~/Library/Logs/ClaudeTeamHop/` — `claudeteamhop.log`, `last-switch.json`, `usage.json`, relay plans
- `~/Library/Application Support/ClaudeTeamHop/usage-samples.json` — the last 3 hours of
  usage readings, for the pace
- `~/Library/Application Support/ClaudeTeamHop/backups/` — copies of anything it overwrites
  (extension storage, session records, archive indexes)
