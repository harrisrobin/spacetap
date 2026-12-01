# Space Tap

Space Tap is an iPad panel for the Spaceman window manager. The Mac companion can inspect visible and hidden workspaces locally. The iPad currently shows its disconnected state. The [implementation plan](docs/native-ipad-workspace-panel-plan.md) covers pairing, workspace selection, and hardware acceptance.

## Run locally

Open `SpaceTap.xcodeproj` in Xcode 27 or later. The project uses Xcode’s JSON configuration format. Select **SpaceTap** and an iPad simulator, or **SpaceTapCompanion** and **My Mac**, then press Run. The companion appears in the menu bar. A standard clone includes both apps, the local Swift package, and the Spaceman reference.

With Spaceman running, choose **Show Workspace Map** from the companion’s menu bar. The capture time tells you when the map was read. Choose **Refresh** after switching workspaces on the keyboard to see the new active workspace and focused tile.

The menu and open workspace map also show live Spaceman health. Checks run immediately and every 3 seconds while either surface is open. A workspace observation becomes stale after 6 seconds; an explicit paused or transition state takes precedence until its own 6-second receipt deadline expires. Health updates do not refresh or replace the captured map.

After pairing, an active iPad panel also keeps these read-only checks running and shows the paired Mac's live health. Workspace evidence, mode evidence, and the authenticated link each keep their own 6-second deadline; a 3-second heartbeat does not make old Spaceman evidence fresh.

The project uses Swift 6 language mode with main-actor isolation in both app targets. The deployment floors are iPadOS 18 and macOS 15. The shared package requires Swift 6.2 or newer. For a physical iPad, choose your development team and an available bundle identifier in Signing & Capabilities.

Run these checks from the repository root:

```sh
swift test --package-path Packages/SpaceTapCore
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTap -destination 'generic/platform=iOS Simulator' build
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion -destination 'platform=macOS' test
```

## Spaceman source

[Spaceman v0.3.8](https://github.com/anomalyco/spaceman/releases/tag/v0.3.8) is checked into `repos/spaceman` as a squashed Git subtree. The upstream [MIT license](repos/spaceman/LICENSE) is included. See [AGENTS.md](AGENTS.md) for the Rust source map.

To refresh, start with a clean working tree, set `release` to the intended upstream tag, and run:

```sh
git subtree pull --prefix=repos/spaceman https://github.com/anomalyco/spaceman.git "$release" --squash
```

Update the release link above and review changes to the CLI and saved layout format against the Mac adapter.
