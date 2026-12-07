//! `[labs]`: experimental features, each behind its own switch and off by default.

use serde::{Deserialize, Serialize};

/// The `[labs]` table as parsed from `config.toml`, accepting both active and retired Lab
/// keys under `deny_unknown_fields` so existing configs continue to load cleanly.
#[derive(Default, Deserialize)]
#[serde(deny_unknown_fields)]
#[allow(dead_code)]
pub(crate) struct RawLabs {
    #[serde(default)]
    pub(crate) scratchpad: bool,
    #[serde(default)]
    pub(crate) activity: bool,
    #[serde(default)]
    pub(crate) focus_follows_mouse: bool,
    #[serde(default)]
    pub(crate) window_overlay: bool,
    #[serde(default)]
    pub(crate) command_tab: bool,
    #[serde(default)]
    pub(crate) swipe_scrub: bool,

    // --- Retired Labs (accepted on read for backward compatibility, never serialized) ---
    #[serde(default)]
    portrait_edge_rows: bool,
    #[serde(default)]
    physical_displays: bool,
    #[serde(default)]
    recent_focus: bool,
    #[serde(default)]
    swipe_switch: bool,
    #[serde(default)]
    empty_workspace_focus: bool,
    #[serde(default)]
    float_follows_display: bool,
    #[serde(default)]
    workspace_steps: bool,
    /// Legacy fallback for `settings.trackpad_swipe_fingers = 4` when that setting is unset.
    #[serde(default)]
    pub(crate) four_finger_swipe: bool,
    #[serde(default)]
    single_window_height: bool,
    #[serde(default)]
    route_all_windows: bool,
    #[serde(default)]
    menu_bar_icon_style: bool,
}

impl From<RawLabs> for LabsConfig {
    fn from(raw: RawLabs) -> Self {
        Self {
            scratchpad: raw.scratchpad,
            activity: raw.activity,
            focus_follows_mouse: raw.focus_follows_mouse,
            window_overlay: raw.window_overlay,
            command_tab: raw.command_tab,
            swipe_scrub: raw.swipe_scrub,
        }
    }
}

/// The `[labs]` table: experimental features, each behind its own switch and off by default.
/// With every switch off Spaceman behaves exactly as if Labs did not exist.
///
/// Deserializes through [`RawLabs`] so retired keys in existing `config.toml` files load
/// cleanly without affecting equality or serialization.
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(from = "RawLabs")]
pub struct LabsConfig {
    /// The i3/sway-style Scratchpad ([`crate::scratchpad`]) and its `⌥\` / `⌥⇧\` shortcuts.
    pub scratchpad: bool,
    /// Settings › Activity: the live arrangement log, doctor diagnostics, and process vitals.
    pub activity: bool,
    /// A tile the pointer rests on takes focus, without a click.
    pub focus_follows_mouse: bool,
    /// Holding the shortcuts' base modifier and Shift (`⌥⇧` by default) shows a card on the
    /// window under the pointer to send it to a workspace, float, pin or swap it.
    pub window_overlay: bool,
    /// `⌘Tab` and `⌘⇧Tab` open Spaceman's Desk Switcher across workspaces instead of the Dock's
    /// app switcher, under a watchdog that gives native `⌘Tab` back if Spaceman dies.
    pub command_tab: bool,
    /// Trackpad workspace swipes glide the Workspace HUD's marker across workspaces while
    /// fingers stay down and commit one workspace switch on release (#831).
    pub swipe_scrub: bool,
}

impl LabsConfig {
    /// Builds a [`LabsConfig`] by asking `enabled` for each [`LabFeature`].
    #[must_use]
    pub fn from_fn(mut enabled: impl FnMut(LabFeature) -> bool) -> Self {
        Self {
            scratchpad: enabled(LabFeature::Scratchpad),
            activity: enabled(LabFeature::Activity),
            focus_follows_mouse: enabled(LabFeature::FocusFollowsMouse),
            window_overlay: enabled(LabFeature::WindowOverlay),
            command_tab: enabled(LabFeature::CommandTab),
            swipe_scrub: enabled(LabFeature::SwipeScrub),
        }
    }

    /// Whether `feature`'s switch is on.
    #[must_use]
    pub const fn enabled(self, feature: LabFeature) -> bool {
        match feature {
            LabFeature::Scratchpad => self.scratchpad,
            LabFeature::Activity => self.activity,
            LabFeature::FocusFollowsMouse => self.focus_follows_mouse,
            LabFeature::WindowOverlay => self.window_overlay,
            LabFeature::CommandTab => self.command_tab,
            LabFeature::SwipeScrub => self.swipe_scrub,
        }
    }
}

/// Every `[labs]` switch, one per experimental feature.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LabFeature {
    /// The i3/sway-style Scratchpad ([`crate::scratchpad`]) and its `⌥\` / `⌥⇧\` shortcuts.
    Scratchpad,
    /// Settings › Activity: the live arrangement log, doctor diagnostics, and process vitals.
    Activity,
    /// A tile the pointer rests on takes focus, without a click.
    FocusFollowsMouse,
    /// Hold `⌥⇧` for a card on the window under the pointer: send, float, pin, swap.
    WindowOverlay,
    /// `⌘Tab` switches windows across workspaces; native `⌘Tab` returns if Spaceman stops.
    CommandTab,
    /// Trackpad swipes scrub across workspaces in the HUD and switch on release.
    SwipeScrub,
}

impl LabFeature {
    /// Every switch, in the order `[labs]` lists them.
    pub const ALL: [Self; 6] = [
        Self::Scratchpad,
        Self::Activity,
        Self::FocusFollowsMouse,
        Self::WindowOverlay,
        Self::CommandTab,
        Self::SwipeScrub,
    ];

    /// The `[labs]` key that turns this feature on.
    #[must_use]
    pub const fn key(self) -> &'static str {
        match self {
            Self::Scratchpad => "scratchpad",
            Self::Activity => "activity",
            Self::FocusFollowsMouse => "focus_follows_mouse",
            Self::WindowOverlay => "window_overlay",
            Self::CommandTab => "command_tab",
            Self::SwipeScrub => "swipe_scrub",
        }
    }

    /// Parses a `[labs]` key such as `activity`.
    #[must_use]
    pub fn parse(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|feature| feature.key() == key)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn from_fn_sets_every_lab_feature_independently() {
        assert_eq!(LabsConfig::from_fn(|_| false), LabsConfig::default());
        for target in LabFeature::ALL {
            let labs = LabsConfig::from_fn(|feature| feature == target);
            for feature in LabFeature::ALL {
                assert_eq!(
                    labs.enabled(feature),
                    feature == target,
                    "target={target:?}, checked={feature:?}"
                );
            }
        }
    }

    #[test]
    fn window_overlay_round_trips_through_toml() {
        let labs: LabsConfig = toml::from_str("window_overlay = true").unwrap();
        assert!(labs.window_overlay);
        assert!(labs.enabled(LabFeature::WindowOverlay));
        assert_eq!(LabsConfig::from_fn(|_| false), LabsConfig::default());
        let written = toml::to_string(&labs).unwrap();
        assert!(written.contains("window_overlay = true"), "{written}");
        assert_eq!(toml::from_str::<LabsConfig>(&written).unwrap(), labs);
        assert_eq!(
            LabFeature::parse("window_overlay"),
            Some(LabFeature::WindowOverlay)
        );
    }

    #[test]
    fn command_tab_is_off_by_default_and_round_trips() {
        assert!(!LabsConfig::default().command_tab);
        let labs: LabsConfig = toml::from_str("command_tab = true").unwrap();
        assert!(labs.enabled(LabFeature::CommandTab));
        let written = toml::to_string(&labs).unwrap();
        assert!(written.contains("command_tab = true"), "{written}");
        assert_eq!(
            LabFeature::parse("command_tab"),
            Some(LabFeature::CommandTab)
        );
    }

    #[test]
    fn swipe_scrub_is_off_by_default_and_round_trips() {
        assert!(!LabsConfig::default().swipe_scrub);
        let labs: LabsConfig = toml::from_str("swipe_scrub = true").unwrap();
        assert!(labs.enabled(LabFeature::SwipeScrub));
        let written = toml::to_string(&labs).unwrap();
        assert!(written.contains("swipe_scrub = true"), "{written}");
        assert_eq!(
            LabFeature::parse("swipe_scrub"),
            Some(LabFeature::SwipeScrub)
        );
    }

    #[test]
    fn retired_labs_deserialize_to_default_and_round_trip_cleanly() {
        assert_eq!(
            toml::from_str::<LabsConfig>("physical_displays = true\n").unwrap(),
            LabsConfig::default()
        );
        let legacy = "
portrait_edge_rows = true
physical_displays = true
recent_focus = true
swipe_switch = true
empty_workspace_focus = true
float_follows_display = true
workspace_steps = true
four_finger_swipe = true
single_window_height = true
route_all_windows = true
menu_bar_icon_style = true
activity = true
";
        let raw: RawLabs = toml::from_str(legacy).unwrap();
        assert!(raw.four_finger_swipe);
        let labs: LabsConfig = toml::from_str(legacy).unwrap();
        assert!(labs.activity);
        assert_eq!(
            labs,
            LabsConfig {
                activity: true,
                ..LabsConfig::default()
            }
        );
        let written = toml::to_string(&labs).unwrap();
        assert!(written.contains("activity = true"), "{written}");
        assert_eq!(toml::from_str::<LabsConfig>(&written).unwrap(), labs);
        for retired in [
            "portrait_edge_rows",
            "physical_displays",
            "recent_focus",
            "swipe_switch",
            "empty_workspace_focus",
            "float_follows_display",
            "workspace_steps",
            "four_finger_swipe",
            "single_window_height",
            "route_all_windows",
            "menu_bar_icon_style",
        ] {
            assert!(!written.contains(retired), "{retired} in {written}");
            assert_eq!(LabFeature::parse(retired), None);
        }
    }
}
