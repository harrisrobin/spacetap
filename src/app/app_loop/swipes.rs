//! Main-thread `SwipeMonitor` lifecycle and live config updates (#832).
//!
//! No trackpad tap is installed while tiling is paused or Spaceman is exiting.
//! While automatic tiling runs, `SwipeMonitor` filters workspace-swipe scroll
//! and momentum events iff both `Config::trackpad_swipe` and
//! `Config::trackpad_swipe_suppress_scroll` are enabled; otherwise it runs
//! `ListenOnly` (without `ScrollWheel` in its event mask) so Space-slide layout
//! holds still work with zero scroll interception.

use super::*;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum SwipeMonitorMode {
    /// Tiling is paused or Spaceman is exiting: drop any installed tap.
    Off,
    /// Tiling is active, without scroll filtering (`ListenOnly`, no `ScrollWheel`).
    ListenOnly,
    /// Tiling is active with workspace swipes and scroll suppression enabled.
    SuppressScroll,
}

#[must_use]
pub(super) const fn desired_swipe_monitor_mode(
    automatic: bool,
    exiting: bool,
    trackpad_swipe: bool,
    suppress_scroll: bool,
) -> SwipeMonitorMode {
    if !automatic || exiting {
        SwipeMonitorMode::Off
    } else if trackpad_swipe && suppress_scroll {
        SwipeMonitorMode::SuppressScroll
    } else {
        SwipeMonitorMode::ListenOnly
    }
}

impl MainThreadAgent {
    pub(super) fn sync_swipe_monitor(&mut self) {
        let mode = desired_swipe_monitor_mode(
            self.automatic,
            self.exit_intent.is_some(),
            self.trackpad_swipe,
            self.trackpad_swipe_suppress_scroll,
        );
        let want_suppress = match mode {
            SwipeMonitorMode::Off => {
                self.cancel_active_scrub();
                self.swipes = None;
                return;
            }
            SwipeMonitorMode::ListenOnly => false,
            SwipeMonitorMode::SuppressScroll => true,
        };
        let want_scrub = self.trackpad_swipe && self.swipe_scrub;
        if !want_scrub {
            self.cancel_active_scrub();
        }
        if let Some(monitor) = &self.swipes
            && monitor.suppresses_scroll() == want_suppress
        {
            monitor.set_fingers(self.swipe_fingers);
            monitor.set_threshold(self.swipe_threshold);
            monitor.set_scrub_mode(want_scrub);
            return;
        }
        // Drop any previous tap before creating the replacement so WindowServer
        // never holds two Spaceman trackpad taps at once.
        self.cancel_active_scrub();
        self.swipes = None;
        let sender = self.actions_sender.clone();
        let wake = Arc::clone(&self.hotkey_wake);
        match macos::SwipeMonitor::install(
            self.swipe_fingers,
            self.swipe_threshold,
            want_scrub,
            want_suppress,
            move |event| match event {
                macos::SwipeEvent::Step(swipe, fingers, point) => {
                    let swipe = WorkerAction::Swipe(swipe, fingers, point);
                    drop(sender.send(Action::Worker(swipe)));
                }
                macos::SwipeEvent::Scrub(scrub, point) => {
                    drop(sender.send(Action::SwipeScrub(scrub, point)));
                    wake();
                }
            },
        ) {
            Ok(monitor) => self.swipes = Some(monitor),
            Err(error) => log_event!("trackpad swipes unavailable: {error}"),
        }
    }

    pub(super) fn set_swipe_threshold(&mut self, threshold: SwipeThreshold) {
        self.swipe_threshold = threshold;
        if let Some(swipes) = &self.swipes {
            swipes.set_threshold(threshold);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn monitor_is_off_whenever_paused_or_exiting_and_filters_only_when_swipes_and_suppression_run()
    {
        for trackpad_swipe in [false, true] {
            for suppress_scroll in [false, true] {
                assert_eq!(
                    desired_swipe_monitor_mode(false, false, trackpad_swipe, suppress_scroll),
                    SwipeMonitorMode::Off,
                    "paused must never install a swipe tap"
                );
                assert_eq!(
                    desired_swipe_monitor_mode(true, true, trackpad_swipe, suppress_scroll),
                    SwipeMonitorMode::Off,
                    "exiting must never keep a swipe tap"
                );
            }
        }

        assert_eq!(
            desired_swipe_monitor_mode(true, false, true, true),
            SwipeMonitorMode::SuppressScroll
        );
        assert_eq!(
            desired_swipe_monitor_mode(true, false, true, false),
            SwipeMonitorMode::ListenOnly
        );
        assert_eq!(
            desired_swipe_monitor_mode(true, false, false, true),
            SwipeMonitorMode::ListenOnly
        );
        assert_eq!(
            desired_swipe_monitor_mode(true, false, false, false),
            SwipeMonitorMode::ListenOnly
        );
    }
}
