# Agents and names desk checklist

Run this by hand on the physical iPad over Wi-Fi before agents and names merge
(harrisrobin/spacetap#65). It checks what fixture and simulator tests cannot:
the real Rex reporting real agents, a jump that brings Rex to the front, a name
that outlives a restart of the companion, window titles read through the real
Accessibility permission, and the console's look on the owner's iPad.

**Simulator results do not count.** Every step below must be seen on the
physical iPad. Agents write this checklist and never claim its result.

**Never put a pairing invitation, a window title, an agent's message or a Rex
session name in a log, a screenshot you share or a shell argument.**

## Record before you start

Note these on the pull request with the results:

- iPad model and iPadOS version
- Mac model and macOS version
- Spaceman version (`/Applications/Spaceman.app/Contents/MacOS/spaceman --version`)
- Rex version (`rex --autostart=false version`)
- The commit under test (`git rev-parse HEAD`)

## Set up

1. Build the companion signed with your development identity, as the README's
   *Signing the companion for local builds* says, so the Accessibility grant
   survives later rebuilds. Install the iPad app from the same commit. Quit any
   other copy of the companion, then launch the freshly built one.
2. In Rex, turn on **Remote Control** (Rex settings). Without it a jump ends
   **Switch unconfirmed**, which step 6 checks on purpose.
3. Start at least three agents in Rex panes, in two sessions, with at least two
   tabs whose labels differ. Leave one asking for a permission, so it is
   **waiting**.
4. Leave **Show window titles on the iPad** off in the companion's menu for now.

## Agents

1. **The console.** Open Space Tap on the iPad full screen.
   *Expect* **MacBook · Ready**, the map, and under it a card titled **Agents**
   listing every agent on the desk, “session · tab”, with its message and age,
   in two columns. The summary reads the counts that are not zero (“1 waiting”).
   The waiting agent's dot and message are amber.
2. **A state change.** Answer the waiting agent's prompt in Rex.
   *Expect* its row to stop being amber within a second, with no row moving.
   Start a new agent: *expect* its row to fade in at the end.
3. **The mark.** *Expect* the Rex tile on the map to carry a 1.5 point amber
   ring and “1 waiting” under its name while an agent waits, and nothing once
   none waits, fails or is done.
4. **Beside another app and in Slide Over.** Put Space Tap beside another app,
   then in Slide Over.
   *Expect* the console to fold into one bar at the bottom (“1 waiting  5 agents”),
   the map to end above it, and a touch on the bar to open a sheet with the
   same rows. Compare with `docs/design/console/console-narrow.png`.
5. **Not updating.** Quit Rex's server, or put the Mac to sleep briefly.
   *Expect* the console to dim and its summary to read **Not updating** within
   about 6 seconds, and the mark to leave the Rex tile. Restart Rex: *expect* the
   list to return within 30 seconds.

## Jumps

6. **A jump.** On the Mac, switch to a workspace without Rex and select a
   different Rex session than the agent's. On the iPad, touch an agent's row.
   *Expect* the Mac to show Rex's workspace with Rex focused, the agent's session
   and tab selected and its pane focused, and the panel to stay at **Ready**.
   Time five jumps, from the touch to the pane focused, and note the slowest on
   the pull request. The Mac allows 2 seconds for the switch and Rex together:
   *expect* each well inside that, and never **Switch unconfirmed** while
   Remote Control is on.
   Then turn Rex's Remote Control off and jump again: *expect*
   **MacBook · Switch unconfirmed** for 5 seconds, with Rex's workspace on screen.
   Turn Remote Control back on.
7. **Focus stays put while only watching.** Type in a text window on the Mac
   while agents change state for a minute.
   *Expect* the frontmost app and the keyboard-focused window never to change.

## Names

8. **Naming.** Hold a card's header on the iPad for half a second.
   *Expect* an alert titled “Workspace 2” with a text field, Save and Cancel.
   Type “Research” and Save. *Expect* “Research” beside the 2 at once, on every
   paired iPad at its next reply. A quick touch on the header still switches.
9. **A restart.** Quit the companion and launch it again.
   *Expect* “Research” to be back once the panel reads **Ready** again.
10. **Removing.** Hold the header again and choose **Remove Name**.
    *Expect* the name to go.

## Titles

11. **Titles off.** With the setting off, *expect* no title on any tile and no
    Accessibility prompt. In **System Settings › Privacy & Security ›
    Accessibility**, Space Tap is not listed or is off.
12. **Turning titles on.** Choose **Show window titles on the iPad**.
    *Expect* an explanation of what leaves the Mac, then macOS asking for the
    Accessibility permission. Grant it.
    *Expect* two windows of one app (two browser windows, say) to read
    differently on their tiles within 3 seconds, and an app with one window to
    keep its name. Change one window's title: *expect* the tile to follow within
    3 seconds. Compare with `docs/design/console/window-titles.png`.
13. **Marks follow titles.** Open a second Rex window showing another session.
    *Expect* each Rex window's mark to count only the agents of the session
    its title names.
14. **The grant outlives a rebuild.** Rebuild the companion with the same
    signed command, launch it, and keep titles on.
    *Expect* titles to keep working with no new prompt. If the menu says
    **Window titles need permission again**, the build was not signed with the
    same identity: note it on the pull request.

## VoiceOver and text size

15. **VoiceOver.** Turn VoiceOver on.
    *Expect* the console to read as “Agents” with its summary, each row as
    “api, auth. Waiting. Wants to run a command. 1 minute ago”, a marked tile
    to add “1 agent waiting”, a named header to read “Workspace 2, Research”
    and offer **Rename** in its actions, and a titled tile to read its app,
    then its title.
16. **The largest text size.** Set the largest accessibility text size.
    *Expect* the console as a bar at every width, its sheet readable with each
    message on its own line, and nothing cut off that the panel needs.

## Afterwards

Turn **Show window titles on the iPad** off again if you do not want titles,
and remove Space Tap from Accessibility in System Settings if you want the
permission gone.
