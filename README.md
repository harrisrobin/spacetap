# Space Tap

Space Tap is an iPad panel for the Spaceman window manager. The Mac companion can inspect visible and hidden workspaces locally. A paired iPad shows Spaceman's health and a live workspace map over Wi-Fi, and switches workspaces and windows with a tap. The [implementation plan](docs/native-ipad-workspace-panel-plan.md) covers pairing, workspace selection, and hardware acceptance.

## Run locally

Open `SpaceTap.xcodeproj` in Xcode 27 or later. The project uses Xcode’s JSON configuration format. Select **SpaceTap** and an iPad simulator, or **SpaceTapCompanion** and **My Mac**, then press Run. The companion appears in the menu bar. A standard clone includes both apps, the local Swift package, and the Spaceman reference.

With Spaceman running, choose **Show Workspace Map** from the companion’s menu bar. The capture time tells you when the map was read. Choose **Refresh** after switching workspaces on the keyboard to see the new active workspace and focused tile.

## Pair an iPad over Wi-Fi

1. Open both apps on the same local network. In the Mac menu, choose **Pair an iPad**.
2. On the iPad, choose **Scan Invitation** and scan the QR code. For camera-free pairing, choose **Copy Invitation** on the Mac and use the iPad’s paste control under **Pair with Mac**. Allow local network access when prompted.
3. Leave the iPad panel visible and close the Mac menu and map. The panel shows the Mac’s name and Spaceman’s health while you keep typing in the same window.

The QR code and copied text carry the same invitation. It expires after 5 minutes or on first successful use. **Create New Invitation** replaces an unused invitation immediately. Use **Revoke Access** for a paired iPad in the Mac menu to disconnect it and require a new invitation.

Space Tap discovers the Mac with Bonjour and falls back to the invitation’s local address. It verifies the Mac’s pinned identity on either route. Allow incoming connections to the companion if the Mac firewall prompts.

Health checks run immediately while a panel or Mac menu is visible. The Mac menu checks every 3 seconds. The panel’s request waits at the Mac for up to 2 seconds and is answered the moment something it shows changes, then the panel asks again; with a companion from before this, it polls every 3 seconds. **Workspace state stale** means the last successful workspace observation is at least 6 seconds old. **Mac not responding** means the iPad has gone 6 seconds without an authenticated reply. Spaceman’s explicit pause and transition reports have their own 6-second lifetime. Health updates leave the captured Mac workspace map fixed between manual refreshes.

## The live map on the iPad

Below its top bar, the paired iPad shows the Mac’s live map as **workspace cards**: a group per display, and a card for each workspace that has windows, is on screen, or has tile details unavailable. Each card has the shape of its display, both displays drawn at one scale, and each tiled window sits at its real position with the app’s icon in the middle. A mint outline marks each display’s on-screen workspace, and the tile with keyboard focus is brighter when the Mac identified it. A display’s other workspaces wait on one **empty line** below its cards. The panel is always dark and follows [the panel design](docs/panel-design.md).

![The panel full screen at 1194 points: two displays side by side](docs/design/built/panel-1194.png)

Beside another app or in Slide Over the groups stack, two cards to a row, with icons alone:

<img src="docs/design/built/panel-375.png" alt="The panel at 375 points" width="280"> <img src="docs/design/built/panel-320.png" alt="The panel at 320 points" width="240">

 It follows the Mac on its own: a workspace switch or focus change made on the Mac keyboard reaches the panel within half a second, because the companion watches Spaceman’s state file. With an older companion it takes up to one 3-second health check. There is nothing to refresh. App icons come from the Mac once and stay cached on the iPad; until one arrives, the tile shows the app’s initial.

The status control in the top bar shows a dot in the status’s tone, the Mac’s name (dropped at narrow widths) and the status words: mint for **Ready**, amber when something needs attention, red for **Switch failed**, grey while connecting or locked. VoiceOver reads the whole status, such as “MacBook · Ready”.

**MacBook · Ready** means the whole panel can be trusted: the Mac is answering, Spaceman’s workspace state is current with automatic tiling confirmed, the Mac read the map within the last 6 seconds, and the iPad holds that map from the companion’s current session. If the map cannot be read while health is otherwise current, the panel says **MacBook · Workspace map unavailable**.

**When the map dims.** The last map stays in view, dimmed, whenever its accuracy is in doubt: **Connecting to MacBook…**, **Mac not responding**, stale or unavailable workspace state, **Workspace map unavailable**, or a map from before the companion restarted. A pause, a transition such as **Spaceman restarting**, or **tiling mode unknown** keep their own labels over an undimmed map, because the map itself is still accurate. Reopening the panel shows the last map dimmed until the Mac verifies it. A cold launch starts with no map.

**When the map hides.** While the Mac is locked or another user’s session is active, the panel shows **MacBook · Mac locked**, a lock and “The map comes back when you unlock.”, and no map, and stays that way through any silence that follows. The map returns only when the unlocked Mac sends it again. Revoking the iPad’s access clears the map and its cached icons.

**Both workspace modes.** The map is right whether Spaceman's per-display workspaces are on or off, and follows a change of setting or an unplugged display on the next read. With them on, every display lists its own workspaces 1 to 10, so two displays can each show a Workspace 1 with its own **On screen** marker and tiles. Named workspaces stay under their assigned display.

The Mac reads the map, and watches Spaceman’s folder, only while a paired iPad is watching, and stops 6 seconds after the last iPad stops asking. The Mac’s own **Workspace Map** window is unchanged: it shows a captured map with its capture time and **Refresh**.

## Taps

At **MacBook · Ready**, the map takes taps:

- **A card’s header** switches the Mac to that workspace, with the focus Spaceman remembers for it. So does a label on the **empty line**, and a card marked **Tile details unavailable**.
- **A tile** shows its workspace and focuses that exact window, hidden or on screen, on any display. A **Window unavailable** tile is not a target. When a card is too crowded for 44-point tiles, its diagram opens a list of its windows instead, and choosing one is the same tap.
- **Previous Workspace** in the top bar returns to the workspace that had focus before, by Spaceman's own history, so a switch made on the Mac keyboard counts.

The thing you pressed lights the moment your finger lands, and every other target waits until the answer; only if the Mac takes longer than 0.4 seconds does the rest of the map fade back. One tap runs at a time, and only at **Ready**: under any other status a press sends nothing and the status control pulses once to say why, and a locked Mac leaves no map to tap. While the panel is in front with a trusted map, the iPad does not auto-lock. The Mac passes each tap to Spaceman at most once and calls it done only when it sees the result in Spaceman's state, within 2 seconds. The panel then shows the result from the tap's own reply, without waiting for the next health check. Neither device ever sends a tap again.

When a tap does not end that way, one of three labels replaces **Ready** for 5 seconds or until the next tap:

- **MacBook · Switch unconfirmed**: the Mac did not see the result within 2 seconds, or no answer reached the iPad within 4 seconds. It may or may not have happened; the next health check shows what did.
- **MacBook · Switch failed**: Spaceman refused the tap (paused, stopping, unreachable) or reported an error for it.
- **MacBook · Target changed**: the workspace or tile was no longer what the iPad showed, or the map was from before the companion restarted. Nothing reached Spaceman.

**View only.** With per-display workspaces on, a number in a Spaceman command means the focused display's workspace, so the Mac names a numbered workspace through one of its windows. A numbered workspace with no window is marked **View only** and takes no tap; on the empty line its label is plain text. Named workspaces, and every workspace with the setting off, always take taps. Taps on a display other than the main one, with per-display workspaces on, need a Spaceman build that includes [anomalyco/spaceman#909](https://github.com/anomalyco/spaceman/pull/909); on an older one those taps end **Switch failed** or **Switch unconfirmed** and nothing moves.

Before taps merge, run the [taps desk checklist](docs/physical-ipad-taps-checklist.md) on the physical iPad. Before the faster link merges, run the [faster link desk checklist](docs/physical-ipad-faster-link-checklist.md). Before the card panel merges, run the [design desk checklist](docs/physical-ipad-design-checklist.md).

## Agents, names and titles

**Agents.** When Rex runs on the Mac, the companion follows the programs in its panes that report a status, through the `rex` command line, without ever starting a Rex server, and only while a paired iPad watches. The panel lists them under the map: a card with two columns at 900 points and wider, one bar that opens a sheet when narrower. Waiting is amber, failed red, done a white dot, and working shows no colour. The Rex window's tile carries the most urgent state and its count. When the companion has not heard from Rex for 6 seconds the console dims and reads **Not updating**. Touching an agent is a **jump**: the Mac switches to Rex's window and Rex shows that agent's session, tab and pane, which needs Rex's **Remote Control** setting.

![The built console at 1194 points](docs/design/built/console-1194.png)

**Names.** Hold a card's header for half a second to name its workspace. The companion keeps names in `~/Library/Application Support/Space Tap`, so they survive a restart and every paired iPad shows them.

**Window titles.** Off by default. With **Show window titles on the iPad** on in the companion's menu and the Accessibility permission granted, the tiles of an app with two or more windows show each window's title. With it off the companion asks macOS nothing. Titles, agent names and messages go only to a paired iPad that is watching while the Mac is unlocked, and neither device stores or logs them.

### Signing the companion for local builds

macOS ties the Accessibility permission to the signature of the build it was granted to, and forgets a grant given to an ad hoc build each time it is rebuilt. To keep the grant, sign local builds of the companion with your development identity. Pass your team on the command line so it stays out of the repository:

```sh
SPACETAP_TEAM=ABCDE12345   # your Apple Developer team ID
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/companion \
  DEVELOPMENT_TEAM="$SPACETAP_TEAM" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" build
open build/companion/Build/Products/Debug/SpaceTapCompanion.app
```

Every build signed this way with the same team and bundle identifier keeps the grant. If the menu says **Window titles need permission again**, the running build was signed differently; grant it again in **System Settings › Privacy & Security › Accessibility**. Signing can ask to use your Keychain the first time. The tests run unsigned as before.

Before agents and names merge, run the [agents desk checklist](docs/physical-ipad-agents-checklist.md) on the physical iPad.

## The spacetap command

The companion carries a `spacetap` command. Choose **Link the spacetap Command…** in its menu to link it as `~/.local/bin/spacetap`. It reaches the running companion through a socket in `~/Library/Application Support/Space Tap` that only your user can open. With no companion running it returns at once, succeeds and prints nothing, so a hook that runs it never breaks its agent.

```sh
spacetap signal --group web --name checkout --state waiting --waiting-for question --message "Which branch?" --pid $$
spacetap signal --group web --name checkout --state working
```

`spacetap signal` reports an **agent** from anywhere: a group, a name, a state (`working`, `waiting`, `failed`, `done` or `none`), what a waiting agent needs (`permission`, `question` or `login`), a message and its process. It appears in the panel's list like a Rex agent. Given a process, it leaves when that process ends; without one, a working state older than 15 minutes shows no state. A signal from a pane Rex already reports changes nothing in the list. Nothing it says is stored or logged.

## Last lines and answers

Both are off until you turn them on in the companion's menu, and with either one on the wide console gains a detail pane beside the list.

**Send agents’ last lines to the iPad** shows the selected agent's last 12 lines in the detail pane, read from its terminal once a second while the panel is on screen at **Ready** and the Mac is unlocked. Lines are never stored or logged, and the iPad forgets them when the panel leaves the screen.

**Answer agents from the iPad** shows the hook entries it adds to `~/.claude/settings.json`, keeps a dated copy of the file, and adds only those entries: `spacetap ask` on each permission request and `spacetap signal --hook` at the end of each turn. A hook's signal only withdraws an ask; it never adds an agent to the panel, and with answering off it is ignored. An agent's permission request then shows on the panel as an **ask** with Deny and Allow, while the terminal's own prompt keeps working; whichever answers first wins. Allow approves that one request, never a rule, and is offered only when the whole request is on screen. For another agent profile, or to remove the hooks:

```sh
spacetap hooks install --settings ~/.claude-work/settings.json
spacetap hooks status --settings ~/.claude-work/settings.json
spacetap hooks uninstall --settings ~/.claude-work/settings.json
```

An agent reads its settings when it starts, so only an agent started after answering is turned on shows asks: start a new one rather than using one already running. Some setups give each session its own copy of `settings.json` through `CLAUDE_CONFIG_DIR`, copied from `~/.claude` when the session starts. There, `spacetap hooks install` run from inside such a session writes that session's copy, not `~/.claude/settings.json`, so turn answering on from the companion's menu or pass `--settings`.

Before last lines and answers merge, run the [answers desk checklist](docs/physical-ipad-answers-checklist.md) on the physical iPad.

![The built console with a detail pane: last lines and an ask](docs/design/built/console-detail-1194.png)

## Build and test

The project uses Swift 6 language mode with main-actor isolation in both app targets. The deployment floors are iPadOS 18 and macOS 15. The shared package requires Swift 6.2 or newer. For a physical iPad, choose your development team and an available bundle identifier in Signing & Capabilities.

Run these checks from the repository root:

```sh
swift test --package-path Packages/SpaceTapCore
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTap -destination 'platform=iOS Simulator,name=iPad (A16)' test
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion -destination 'platform=macOS' test
python3 -m unittest qa/tests/test_spaceman_read_proxy.py
```

The package tests include the `spacetap` command's own (`SpaceTapCommandTests`): its socket client, the permission hook's input and answer, and the settings-file edits. The companion's tests build the `spacetap` target, which the companion bundles, and run that real command against a companion socket in a temporary folder. Use an installed iPad simulator name for the iPad test destination. For the two six-second deadline checks on a real iPad, follow the [physical Wi-Fi acceptance procedure](docs/physical-ipad-health-acceptance.md). Before the live map merges, run the [live map desk checklist](docs/physical-ipad-live-map-checklist.md) on the physical iPad.

## Spaceman source

[Spaceman `dev` at d79e559](https://github.com/anomalyco/spaceman/commit/d79e5598fcf5fbc9a031b6d5eb6b84346cf28303), a few commits after v0.3.10, is checked into `repos/spaceman` as a squashed Git subtree. It is pinned to a commit instead of a release because taps on other displays rely on [anomalyco/spaceman#909](https://github.com/anomalyco/spaceman/pull/909), which no release includes yet. The upstream [MIT license](repos/spaceman/LICENSE) is included. See [AGENTS.md](AGENTS.md) for the Rust source map.

To refresh, start with a clean working tree, set `release` to the intended upstream tag, and run:

```sh
git subtree pull --prefix=repos/spaceman https://github.com/anomalyco/spaceman.git "$release" --squash
```

Update the release link above and review changes to the CLI and saved layout format against the Mac adapter.
