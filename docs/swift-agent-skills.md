# Agent skills for Space Tap

This repository includes `swift-concurrency`, `swift-testing-expert` and `uikit-expert`. Codex and Antigravity CLI read `.agents/skills` directly. Claude Code uses relative links from `.claude/skills` to those same directories. Upstream revisions are recorded in [skills-lock.json](../skills-lock.json). The workspace already has access to a general `write-swift` skill on the development Mac. These three give future contributors deeper guidance on the code we actually ship. Research checked December 1, 2026 against the [project plan](native-ipad-workspace-panel-plan.md) and upstream skill sources.

## Swift across the two apps

**`swift-concurrency` by Antoine van der Lee.** Both app targets use Swift 6 with main-actor isolation. This skill covers actor isolation, cancellation, and data that crosses actors. Use it when reviewing the boundary between the AppKit panel and the Spaceman reader, or deciding what a refresh that finishes after session lock may publish. MIT licensed. [Skill source](https://github.com/AvdLee/Swift-Concurrency-Agent-Skill/blob/main/skills/swift-concurrency/SKILL.md) · [License](https://github.com/AvdLee/Swift-Concurrency-Agent-Skill/blob/main/LICENSE)

**`swift-testing-expert` by Antoine van der Lee.** Its async and parameterized testing guidance fits Space Tap’s existing Swift Testing suites. Use it to exercise late replies, failed refreshes and reconnections with controlled inputs. Keep real keyboard focus and physical iPad interaction as separate acceptance checks. MIT licensed. [Skill source](https://github.com/AvdLee/Swift-Testing-Agent-Skill/blob/main/swift-testing-expert/SKILL.md) · [License](https://github.com/AvdLee/Swift-Testing-Agent-Skill/blob/main/LICENSE)

For a fresh installation, run the commands below from the repository root. The CLI defaults to project scope. [Skills CLI installation reference](https://github.com/vercel-labs/skills/blob/main/docs/commands.md)

```sh
npx skills@latest add AvdLee/Swift-Concurrency-Agent-Skill --skill swift-concurrency -a codex claude-code antigravity-cli
npx skills@latest add AvdLee/Swift-Testing-Agent-Skill --skill swift-testing-expert -a codex claude-code antigravity-cli
```

## UIKit for the workspace panel

**`uikit-expert` by Ivan Magda.** The collection-view guide explains how to give each item a stable ID and update its contents separately. In Space Tap, changing the focused tile should update its marker without replacing the tile under someone’s finger. The skill also covers compositional layout for the wide and narrow presentations and checks API availability against the deployment target. MIT licensed. [UIKit Expert](https://github.com/ivan-magda/uikit-expert-skill) · [Collection-view reference](https://github.com/ivan-magda/uikit-expert-skill/blob/main/uikit-expert/references/modern-collection-views.md)

```sh
npx skills@latest add ivan-magda/uikit-expert-skill --skill uikit-expert -a codex claude-code antigravity-cli
```

**Use Apple’s `app-resizability` when testing window sizes.** I verified the exact skill name and exported its reference files from Xcode 27.2 (27B52). It helps catch assumptions about the main screen, orientation and safe areas when a scene shrinks. To make just this skill available to Codex in a checkout, run these commands from the repo root. [Apple’s UIKit session](https://developer.apple.com/videos/play/wwdc2026/278/)

```sh
export_dir=$(mktemp -d)
xcrun agent skills export "$export_dir/xcode-skills"
mkdir -p .agents/skills
cp -R "$export_dir/xcode-skills/app-resizability" .agents/skills/
```

**Add `ios-accessibility` by Daniel Devesa with the first tappable tiles.** It has separate UIKit references for VoiceOver and Dynamic Type, plus manual testing workflows. Give two windows from the same app distinct spoken positions, then verify both remain reachable at large text sizes on a physical iPad. For the Mac companion’s custom AppKit elements, use Apple’s role-specific accessibility guidance. MIT licensed. [Skill source](https://github.com/dadederk/iOS-Accessibility-Agent-Skill/tree/main/ios-accessibility) · [AppKit custom controls](https://developer.apple.com/documentation/appkit/custom-controls)

```sh
npx skills add dadederk/iOS-Accessibility-Agent-Skill --skill ios-accessibility -a codex
```

## For later milestones

**Mac panel changes.** I’d keep the real keyboard-focus check as the acceptance test for opening and refreshing the nonactivating panel. I reviewed `appkit-design` for choosing AppKit controls and managing windows. It targets macOS 26/27 and expects two additional tools, `sdk-search` and `sdk-api`. That makes it a lower priority for this macOS 15 companion. [AppKit Design](https://github.com/markmals/mac-dev-skills/blob/main/plugins/appkit/skills/appkit-design/SKILL.md)

**Pairing and transport.** Add `axiom-networking` when implementing Bonjour, the TLS listener and reconnection. Its Codex edition includes references for connection lifecycle, framing and TLS failures. Start with its `NWConnection` examples on the project’s iPadOS 18 and macOS 15 deployment floors. The newer structured-concurrency networking APIs require OS 26. [Axiom’s Codex skill](https://github.com/CharlesWiltgen/Axiom/tree/main/axiom-codex/skills/axiom-networking) · [Apple’s peer-to-peer sample](https://developer.apple.com/documentation/network/building-a-custom-peer-to-peer-protocol)

```sh
npx skills add https://github.com/CharlesWiltgen/Axiom/tree/main/axiom-codex/skills/axiom-networking --skill axiom-networking -a codex
```
