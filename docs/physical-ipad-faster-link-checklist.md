# Faster link desk checklist

Run this by hand on the physical iPad over Wi-Fi before the faster link merges
(harrisrobin/spacetap#58). It checks what fixture and simulator tests cannot:
how quickly a switch made on the real Mac keyboard reaches the panel, the
status words on a real desk, and what the companion costs the Mac at rest.

**Simulator results do not count.** Every step below must be seen on the
physical iPad. Agents write this checklist and never claim its result.

**Never put a pairing invitation in a log, a screenshot or a shell argument.**
Keep the iPad's existing pairing with this Mac.

## Record before you start

Note these on the pull request with the results:

- iPad model and iPadOS version
- Mac model and macOS version
- Spaceman version (`/Applications/Spaceman.app/Contents/MacOS/spaceman --version`)
- The commit under test (`git rev-parse HEAD`)
- The network: a Wi-Fi network name or a redacted description

## Set up

1. Build and install the iPad app and build the Mac companion from that commit.
   Quit any other copy of the companion, then launch the freshly built one.
2. Confirm Spaceman is in automatic mode and answering:
   `/Applications/Spaceman.app/Contents/MacOS/spaceman ctl status` reports `"mode":"automatic"`.
3. On the Mac, put the keyboard focus in a text window you will type in, and
   close the companion's menu and **Workspace Map** window.
4. Have a phone that records slow-motion video ready for step 2.

## Steps

1. **Open the panel.** Open Space Tap on the iPad full screen.
   *Expect* **MacBook · Ready** and the map undimmed, as before this change.
2. **Twenty keyboard switches.** Prop the phone so one slow-motion video shows
   both the Mac keyboard and the iPad. Start recording. Switch workspaces with
   Spaceman's shortcut twenty times, waiting about two seconds between switches
   and alternating between at least two workspaces, some on each display if you
   have two. Stop recording.
   *Expect* the **On screen** marker to move within half a second of the key
   press in at least 19 of the 20 switches. Count frames from the key going down
   to the marker moving (at 240 frames a second, half a second is 120 frames) and
   note the slowest switch.
3. **Change focus with the Mac keyboard.** Move focus to another tile with
   Spaceman's focus shortcut a few times.
   *Expect* the focus outline to follow at once, like the switches.
4. **Lock and unlock the Mac.** Lock the screen (Control-Command-Q), wait
   10 seconds, then unlock.
   *Expect* **MacBook · Mac locked** within about 3 seconds of locking, with no map,
   then the current map and **MacBook · Ready** within a few seconds of unlocking,
   never the layout from before the lock first.
5. **Pause and resume Spaceman.** Pause Spaceman from its menu bar item, wait
   10 seconds, then resume it.
   *Expect* **MacBook · Spaceman paused** with the map undimmed while paused, then
   **MacBook · Ready** again after resuming.
6. **Wi-Fi off and on.** Turn the iPad's Wi-Fi off for 15 seconds, then on.
   *Expect* **MacBook · Mac not responding** about 6 seconds after Wi-Fi goes off,
   the map dimmed, then **MacBook · Ready** within a few seconds of Wi-Fi coming
   back, without pairing again.
7. **The desk at rest.** Leave the panel at **MacBook · Ready** and touch nothing
   on the Mac. Open Activity Monitor, search for `spaceman`, set **View → Update
   Frequency** to **Very Often (1 sec)**, then switch back to your text window
   and watch Activity Monitor for 60 seconds without touching the desk.
   *Expect* only Spaceman's own long-running processes. No stream of short-lived
   `spaceman` processes appears; at most two show up in the whole minute.
8. **Tap a few times.** Tap a hidden workspace's header, a tile on another
   workspace, and **Previous Workspace**.
   *Expect* each to light at once and end in the right place with **MacBook ·
   Ready**, exactly as before this change.
9. **The Mac keeps its focus.** With your text window focused on the Mac, watch
   the panel for 30 seconds while switching once from the iPad and once from the
   keyboard. Then choose **Show Workspace Map** from the companion's menu, press
   **Refresh**, and close it.
   *Expect* the same frontmost app and the same keyboard-focused window
   throughout: the companion never comes forward while the iPad watches, and the
   Mac's own map window behaves as before. (`AGENTS.md` asks for this whenever
   the way the Mac map refreshes changes.)

## Optional: older partners

These need a build of the other side from `main` before this change.

10. **An older panel with this companion.** Install the iPad app from `main`
    and open it.
    *Expect* **MacBook · Ready** and a keyboard switch reaching the panel within
    one 3-second health check, as before.
11. **This panel with an older companion.** Run the companion from `main` with
    the iPad app from this commit.
    *Expect* the same: **MacBook · Ready** and the 3-second poll.

## Results

Post on harrisrobin/spacetap#58: the details recorded above, each step's
outcome, the count of switches under half a second out of 20 and the slowest
one, and what Activity Monitor showed in step 7.
