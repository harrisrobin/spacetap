# Space Tap

Space Tap is an iPad panel for the Spaceman window manager. The Mac companion can inspect visible and hidden workspaces locally. A paired iPad shows Spaceman's health and a read-only live workspace map over Wi-Fi. The [implementation plan](docs/native-ipad-workspace-panel-plan.md) covers pairing, workspace selection, and hardware acceptance.

## Run locally

Open `SpaceTap.xcodeproj` in Xcode 27 or later. The project uses Xcode’s JSON configuration format. Select **SpaceTap** and an iPad simulator, or **SpaceTapCompanion** and **My Mac**, then press Run. The companion appears in the menu bar. A standard clone includes both apps, the local Swift package, and the Spaceman reference.

With Spaceman running, choose **Show Workspace Map** from the companion’s menu bar. The capture time tells you when the map was read. Choose **Refresh** after switching workspaces on the keyboard to see the new active workspace and focused tile.

## Pair an iPad over Wi-Fi

1. Open both apps on the same local network. In the Mac menu, choose **Pair an iPad**.
2. On the iPad, choose **Scan Invitation** and scan the QR code. For camera-free pairing, choose **Copy Invitation** on the Mac and use the iPad’s paste control under **Pair with Mac**. Allow local network access when prompted.
3. Leave the iPad panel visible and close the Mac menu and map. The panel shows the Mac’s name and Spaceman’s health while you keep typing in the same window.

The QR code and copied text carry the same invitation. It expires after 5 minutes or on first successful use. **Create New Invitation** replaces an unused invitation immediately. Use **Revoke Access** for a paired iPad in the Mac menu to disconnect it and require a new invitation.

Space Tap discovers the Mac with Bonjour and falls back to the invitation’s local address. It verifies the Mac’s pinned identity on either route. Allow incoming connections to the companion if the Mac firewall prompts.

Health checks run immediately and every 3 seconds while a panel or Mac menu is visible. **Workspace state stale** means the last successful workspace observation is at least 6 seconds old. **Mac not responding** means the iPad has gone 6 seconds without an authenticated reply. Spaceman’s explicit pause and transition reports have their own 6-second lifetime. Health updates leave the captured Mac workspace map fixed between manual refreshes.

## The live map on the iPad

Below its status, the paired iPad shows the Mac’s live map: a group per display, a row per workspace with an **On screen** marker on each display’s visible workspace, and one app icon per tiled window, read top to bottom and then left to right. The focused tile has an outline when the Mac identified it. It follows the Mac on its own: a workspace switch or focus change made on the Mac keyboard reaches the panel within one 3-second health check. There is nothing to refresh and nothing to tap yet. App icons come from the Mac once and stay cached on the iPad; until one arrives, the tile shows the app’s initial.

**MacBook · Ready** means the whole panel can be trusted: the Mac is answering, Spaceman’s workspace state is current with automatic tiling confirmed, the Mac read the map within the last 6 seconds, and the iPad holds that map from the companion’s current session. If the map cannot be read while health is otherwise current, the panel says **MacBook · Workspace map unavailable**.

**When the map dims.** The last map stays in view, dimmed, whenever its accuracy is in doubt: **Connecting to MacBook…**, **Mac not responding**, stale or unavailable workspace state, **Workspace map unavailable**, or a map from before the companion restarted. A pause, a transition such as **Spaceman restarting**, or **tiling mode unknown** keep their own labels over an undimmed map, because the map itself is still accurate. Reopening the panel shows the last map dimmed until the Mac verifies it. A cold launch starts with no map.

**When the map hides.** While the Mac is locked or another user’s session is active, the panel shows **MacBook · Mac locked** and no map, and stays that way through any silence that follows. The map returns only when the unlocked Mac sends it again. Revoking the iPad’s access clears the map and its cached icons.

The Mac reads the map only while a paired iPad is watching, and stops 6 seconds after the last iPad stops asking. The Mac’s own **Workspace Map** window is unchanged: it shows a captured map with its capture time and **Refresh**.

## Build and test

The project uses Swift 6 language mode with main-actor isolation in both app targets. The deployment floors are iPadOS 18 and macOS 15. The shared package requires Swift 6.2 or newer. For a physical iPad, choose your development team and an available bundle identifier in Signing & Capabilities.

Run these checks from the repository root:

```sh
swift test --package-path Packages/SpaceTapCore
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTap -destination 'platform=iOS Simulator,name=iPad (A16)' test
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion -destination 'platform=macOS' test
```

Use an installed iPad simulator name for the iPad test destination. For the two six-second deadline checks on a real iPad, follow the [physical Wi-Fi acceptance procedure](docs/physical-ipad-health-acceptance.md). Before the live map merges, run the [live map desk checklist](docs/physical-ipad-live-map-checklist.md) on the physical iPad.

## Spaceman source

[Spaceman `dev` at d79e559](https://github.com/anomalyco/spaceman/commit/d79e5598fcf5fbc9a031b6d5eb6b84346cf28303), a few commits after v0.3.10, is checked into `repos/spaceman` as a squashed Git subtree. It is pinned to a commit instead of a release because taps on other displays rely on [anomalyco/spaceman#909](https://github.com/anomalyco/spaceman/pull/909), which no release includes yet. The upstream [MIT license](repos/spaceman/LICENSE) is included. See [AGENTS.md](AGENTS.md) for the Rust source map.

To refresh, start with a clean working tree, set `release` to the intended upstream tag, and run:

```sh
git subtree pull --prefix=repos/spaceman https://github.com/anomalyco/spaceman.git "$release" --squash
```

Update the release link above and review changes to the CLI and saved layout format against the Mac adapter.
