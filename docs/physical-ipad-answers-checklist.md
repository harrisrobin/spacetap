# Last lines and answers desk checklist

Run this by hand on the physical iPad over Wi-Fi before last lines and answers
merge (harrisrobin/spacetap#75). It checks what fixture and simulator tests
cannot: a real agent's terminal text reaching the iPad only when it should, a
real permission hook answered from the panel beside the terminal's own prompt,
and the detail pane's look and timing on the owner's iPad.

**Simulator results do not count.** Every step below must be seen on the
physical iPad. Agents write this checklist and never claim its result.

**Never put a pairing invitation, an agent's terminal text, a permission
request or a Rex session name in a log, a screenshot you share or a shell
argument.**

## Record before you start

Note these on the pull request with the results:

- iPad model and iPadOS version
- Mac model and macOS version
- Claude Code version (`claude --version`); the hook was measured on 2.1.339
- Rex version (`rex --autostart=false version`)
- The commit under test (`git rev-parse HEAD`)

## Set up

1. Build and launch the companion and the iPad app from the commit under test,
   as for the agents checklist. Quit any other copy of the companion first.
2. In the companion's menu, check that **Send agents’ last lines to the iPad**
   and **Answer agents from the iPad** are both **off**. Start from there.
3. Start two Claude Code agents in Rex panes, in different sessions, each in
   the default permission mode, so each asks before it runs a shell command.
4. Pair the iPad if it is not paired, and open Space Tap full screen at
   **MacBook · Ready** with the console showing.

## Both off

1. **No terminal text.** With both settings off, select nothing and wait a minute.
   *Expect* the console in its list form, two columns, exactly as before this
   stage: no detail pane and no lines. A tap on a row is a jump, as before.
2. **No asks.** Make an agent ask to run a command.
   *Expect* the terminal's prompt as usual, the row amber, and nothing on the
   panel to answer it with.

## Last lines

1. **Turning it on.** Choose **Send agents’ last lines to the iPad**.
   *Expect* an alert saying what leaves the Mac, then a check mark. On the
   iPad, *expect* the console to become two panes, 292 points tall: the list
   at 400 points and a detail pane beside it. Compare with
   `docs/design/console/console-detail.png`.
2. **Following.** Without touching a row, *expect* the detail to show the most
   urgent agent. Type in that agent's terminal, or let it work.
   *Expect* its last lines to follow within a second or two, newest at the
   bottom, in monospaced type, with no colour codes or stray symbols.
3. **Selecting.** Tap another row.
   *Expect* it to sit on the tile colour, the detail to show its name and its
   lines, and no jump. Tap **Jump to it**: *expect* the Mac to show that agent's
   terminal, as a jump from the list did before.
4. **Beside another app.** Put Space Tap beside another app.
   *Expect* the bar; open the sheet and tap a row: *expect* it to open in place
   with its lines and **Jump to it**. Tap it again to close it.
5. **Leaving the screen.** Switch to another app on the iPad and back.
   *Expect* the lines to be gone at first and to return within a second or two.
6. **Turning it off.** Turn the setting off in the menu.
   *Expect* the lines to leave the iPad within about 2 seconds and the console to
   return to its list form.

## Answers

1. **Turning it on.** Choose **Answer agents from the iPad**.
   *Expect* an alert showing the hook entries it will add to
   `~/.claude/settings.json`: a `PermissionRequest` entry running `spacetap ask`
   and a `Stop` entry running `spacetap signal --hook`, and nothing after each tool.
   If an earlier build added a `PostToolUse` entry running `spacetap signal --hook`,
   *expect* it gone from the file.
   Choose **Add Hooks and Turn On**. *Expect* a check mark, `~/.local/bin/spacetap`
   to exist, a copy of the settings file named `settings.json.before-spacetap-<date>`
   beside it, and `diff` between the copy and the file to show only Space Tap's
   entries added. If your settings file is a link, *expect* it to still be a link.
2. **Allow.** Start a new Claude Code agent in a Rex pane, after step 1: an
   agent reads its settings when it starts, so the two from set-up have no hook
   and show no asks. Use this agent for the steps below. Make it ask to run a
   harmless command, such as `ls`.
   *Expect*, within a second, the ask at the foot of the detail pane: “RUN A
   COMMAND” in amber, the whole command, Deny and Allow. *Expect* both buttons at
   40% for a moment before they brighten. Tap **Allow**.
   *Expect* the command to run in the terminal at once, the terminal's prompt to
   close, and the ask to fade off the panel. In the terminal, *expect* no new
   “always allow” rule: the next identical command asks again.
3. **Deny.** Make the agent ask again and tap **Deny**.
   *Expect* the agent to be told no, and to carry on without running it.
4. **The terminal first.** Make the agent ask again and answer **in the
   terminal** before touching the iPad.
   *Expect* the terminal to take the answer at once, without waiting, and the
   ask to leave the panel within a few seconds, as Rex stops reporting the pane
   as waiting; at the latest when the agent's turn ends, or at 120 seconds.
5. **Nobody answers.** Make the agent ask and touch nothing for two minutes.
   *Expect* the terminal's prompt to stay usable throughout, and the ask to leave
   the panel at 120 seconds while the terminal still asks.
6. **Too long.** Ask the agent to run a command of more than 8 lines, or to
   edit a file with a long change.
   *Expect* the ask with its first lines, “Too long to answer here”, Deny and
   **Jump to it**, and no Allow.
7. **Already answered.** Make the agent ask, answer in the terminal, and tap
   **Allow** on the iPad before the ask leaves it.
   *Expect* nothing to run twice and the status to read **MacBook · Already
   answered** for 5 seconds.
8. **In the sheet.** Beside another app, make an agent ask, open the sheet and
   tap its row.
   *Expect* its lines, then the ask with Deny, Jump to it and Allow in one row.
   Allow works as in step 2.
9. **Outside Rex.** In a plain terminal (Terminal.app), start Claude Code in a
   project folder and make it ask.
   *Expect* a row named after the folder (“myproject · agent”), waiting, with the
   ask on it. Answering works as in step 2, and the row leaves with its ask. Let
   the agent work without asking: *expect* no row for it, since a hook's signal
   never adds an agent.
10. **Locking.** With an ask showing, lock the Mac.
    *Expect* the panel to show **Mac locked** with no map, no console, no lines
    and no ask, and the terminal's prompt still waiting. Unlock: *expect* the
    lines to return; the old ask does not come back, the prompt is still yours.
11. **Turning it off.** Turn answering off in the menu with an ask showing.
    *Expect* the ask to leave the panel at once and the terminal's prompt to stay.
    Make the agent ask again: *expect* nothing on the panel and no delay at the
    terminal. Remove the hooks when you are done if you like:
    `spacetap hooks uninstall --settings ~/.claude/settings.json`.

## The look

Put a screenshot of the iPad beside `docs/design/console/console-detail.png`
and `docs/design/built/console-detail-1194.png`, and note what differs.
