# Space Tap

Read [the plan](docs/native-ipad-workspace-panel-plan.md) for workspace selection, connection states, and acceptance criteria. The first implementation milestone is the Mac adapter and read-only diagnostics.

- Put the resizable UIKit panel in `Apps/iPad`, the menu-bar app and Spaceman integration in `Apps/Mac`, and platform-independent wire types in `Packages/SpaceTapCore`. Xcode automatically includes source files added to either app folder.
- Keep the iPad independent of Spaceman’s saved layout format. The Mac owns decoding and calls the installed CLI with fixed arguments. It reads `ctl debug` and `ctl status` over Spaceman's control socket with the same fixed words, at most two connections at a time, and falls back to the CLI when the socket cannot be used. Queue admission alone cannot confirm a tap. Reconcile from observed state and never replay an unanswered command.
- Use Swift Testing for shared behavior. [README.md](README.md) lists the build and test commands.
- When changing how the Mac workspace map opens or refreshes, verify on a real Mac that each action preserves the frontmost app and the keyboard-focused window.

## Look up Spaceman behavior locally

Read `repos/spaceman/` before relying on a Spaceman command, field, or state transition. This is a read-only upstream reference. Keep it outside app targets, package dependencies and resource bundles. Refresh it with the subtree procedure in the README.

| Question | Start in repos/spaceman/ |
| --- | --- |
| What arguments does the CLI accept? | `docs/controls.md` |
| What happens after a tap? | `src/app/app_loop/controls.rs` for queue admission, `src/app/switching/target.rs` for target selection |
| Which windows does the live debug response include? | `src/app/runtime/debug.rs` |
| How are hidden layouts and slots persisted? | `src/workspace/state.rs`, then follow its types and fixtures |

For compatibility work, check the installed Spaceman version against the vendored release. Treat the saved state as an internal format. Preserve workspace switching when only hidden tile decoding fails.

## Agent skills

### Issue tracker

Track Space Tap issues and specs in `harrisrobin/spacetap`. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the five labels defined in `docs/agents/triage-labels.md`.

### Domain docs

The iPad app and Mac companion share one glossary and one set of architecture decisions. See `docs/agents/domain.md`.
