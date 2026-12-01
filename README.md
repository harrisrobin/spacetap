# Space Tap

Space Tap is an iPad panel for the Spaceman window manager. The Mac companion can inspect visible and hidden workspaces locally. A paired iPad shows read-only Spaceman health over Wi-Fi. The [implementation plan](docs/native-ipad-workspace-panel-plan.md) covers pairing, workspace selection, and hardware acceptance.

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

## Build and test

The project uses Swift 6 language mode with main-actor isolation in both app targets. The deployment floors are iPadOS 18 and macOS 15. The shared package requires Swift 6.2 or newer. For a physical iPad, choose your development team and an available bundle identifier in Signing & Capabilities.

Run these checks from the repository root:

```sh
swift test --package-path Packages/SpaceTapCore
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTap -destination 'platform=iOS Simulator,name=iPad (A16)' test
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion -destination 'platform=macOS' test
```

Use an installed iPad simulator name for the iPad test destination. For the two six-second deadline checks on a real iPad, follow the [physical Wi-Fi acceptance procedure](docs/physical-ipad-health-acceptance.md).

## Spaceman source

[Spaceman v0.3.8](https://github.com/anomalyco/spaceman/releases/tag/v0.3.8) is checked into `repos/spaceman` as a squashed Git subtree. The upstream [MIT license](repos/spaceman/LICENSE) is included. See [AGENTS.md](AGENTS.md) for the Rust source map.

To refresh, start with a clean working tree, set `release` to the intended upstream tag, and run:

```sh
git subtree pull --prefix=repos/spaceman https://github.com/anomalyco/spaceman.git "$release" --squash
```

Update the release link above and review changes to the CLI and saved layout format against the Mac adapter.
