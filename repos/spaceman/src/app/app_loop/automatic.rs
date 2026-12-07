use super::*;

impl MainThreadAgent {
    pub(super) fn tick_automatic(&mut self) {
        self.tick_hotkey_health();
        if !self.automatic {
            // Hotkey failure may have paused inside this iteration.
            return;
        }
        // `NSWorkspace` flags activations; asking LaunchServices for the
        // frontmost app on every tick cost a synchronous XPC 40 times a second.
        let check_frontmost = self.events.take_frontmost_changed()
            || self.last_frontmost_check.elapsed() >= FRONTMOST_FALLBACK_INTERVAL;
        let frontmost_changed = check_frontmost && {
            self.last_frontmost_check = Instant::now();
            let current = macos::frontmost_application();
            std::mem::replace(&mut self.frontmost_application, current)
                != self.frontmost_application
        };
        if frontmost_changed {
            self.last_activity = Instant::now();
            self.opening_until = Some(Instant::now() + WINDOW_OPENING_SETTLE);
            self.activation_refresh_at = Some(Instant::now() + APPLICATION_ACTIVATION_SETTLE);
            // Background cycles and previews yield to activation changes. Explicit
            // user commands (switch, move, focus) change the frontmost app
            // themselves; cancelling them here would abort our own work.
            if self.worker.is_interruptible_busy() {
                self.cancelled.store(true, Ordering::Release);
            }
        }
        if macos::take_active_space_changed() {
            // A desktop or fullscreen slide, or fingers that may be swiping
            // to another desktop (#513): a background cycle under way would
            // lay out both Spaces' windows together, so stop it, and retile
            // once the slide settles (#334).
            self.last_activity = Instant::now();
            self.set_drag_outline(None);
            self.clear_focus_cues();
            if self.worker.is_interruptible_busy() {
                self.cancelled.store(true, Ordering::Release);
            }
            let settled = Instant::now() + SPACE_TRANSITION_SETTLE;
            self.observation_recheck = Some(
                self.observation_recheck
                    .map_or(settled, |recheck| recheck.min(settled)),
            );
        }
        let activation_ready = self
            .activation_refresh_at
            .is_none_or(|refresh_at| Instant::now() >= refresh_at);
        if activation_ready && self.activation_refresh_at.take().is_some() {
            self.events.invalidate();
        }
        let mouse_down = macos::mouse_down();
        if mouse_down {
            self.last_activity = Instant::now();
        }
        let mut tick_outputs: Option<macos::DisplayOutputs> = None;
        let pointer = (mouse_down || self.mouse_was_down)
            .then(macos::mouse_position)
            .flatten();
        // Probe Mission Control on press/release edges and every
        // MISSION_CONTROL_RECHECK while held rather than 40 times a second.
        let expose_active = if mouse_down || self.mouse_was_down {
            let edge = mouse_down != self.mouse_was_down;
            let now = Instant::now();
            let due = edge
                || self
                    .last_mc_probe
                    .is_none_or(|at| now.saturating_duration_since(at) >= MISSION_CONTROL_RECHECK);
            if due {
                self.last_mc_probe = Some(now);
                if tick_outputs.is_none() {
                    tick_outputs = macos::outputs().ok();
                }
                self.last_expose_active = tick_outputs
                    .as_ref()
                    .is_some_and(|outputs| macos::mission_control_active(&outputs.screens()));
            }
            self.last_expose_active
        } else {
            self.last_expose_active = false;
            false
        };
        if expose_active {
            self.gesture_tracker.clear();
            self.worker_gesture_in_flight = false;
            self.set_drag_outline(None);
            self.clear_focus_cues();
            if self.worker.is_interruptible_busy() {
                self.cancelled.store(true, Ordering::Release);
            }
            let recheck = Instant::now() + MISSION_CONTROL_RECHECK;
            self.observation_recheck = Some(
                self.observation_recheck
                    .map_or(recheck, |existing| existing.min(recheck)),
            );
        } else if !self.mouse_was_down && mouse_down {
            // Core Graphics hit-testing and readback do not send synchronous
            // AX messages to another app from the main-thread input loop.
            self.gesture_tracker.begin_pressed(
                pointer.map(macos::windows_at_point).unwrap_or_default(),
                pointer,
                Some(Instant::now()),
            );
        } else if mouse_down
            && self.gesture_tracker.is_active()
            && let Some(point) = pointer
        {
            self.gesture_tracker.observe_point_at(point, Instant::now());
        }
        if !expose_active && self.mouse_was_down && !mouse_down {
            let frames = self
                .gesture_tracker
                .is_active()
                .then(macos::window_server_frames)
                .flatten();
            if let Some(gesture) = self.gesture_tracker.finish(
                |window| frames.as_ref()?.get(&window.window_id).copied(),
                pointer,
            ) {
                self.queue_worker_input(QueuedInput::Gesture(gesture));
            }
            self.events.invalidate();
            self.sync_focus_cues();
        } else if !expose_active
            && mouse_down
            && !self.worker.is_busy()
            && self.pending_inputs.is_empty()
            && self.gesture_tracker.is_active()
            && self
                .gesture_tracker
                .should_sample_frames(pointer, Instant::now())
            // One window-list copy per moved/settling preview tick, however many candidates exist.
            && let Some(frames) = macos::window_server_frames().inspect(|_| {
                self.gesture_tracker.note_frames_sampled(pointer);
            })
            && let Some(gesture) = self.gesture_tracker.preview(
                |window| frames.get(&window.window_id).copied(),
                pointer,
            )
        {
            let sent = match tick_outputs.take() {
                Some(outputs) => self
                    .worker
                    .send(WorkerCommand::Gesture(gesture, true, outputs)),
                None => self
                    .worker
                    .send_with_outputs(|outputs| WorkerCommand::Gesture(gesture, true, outputs)),
            };
            if sent {
                self.worker_gesture_in_flight = true;
            }
            self.sync_focus_cues();
        }
        self.tick_hover(mouse_down || self.mouse_was_down, &mut tick_outputs);
        self.mouse_was_down = mouse_down;
        self.dispatch_pending_input_with(&mut tick_outputs);
        if !mouse_down || !self.gesture_tracker.has_drop_preview() {
            self.set_drag_outline(None);
        }
        if !mouse_down
            && !self.worker.is_busy()
            && self.pending_inputs.is_empty()
            && {
                let window_created = self.events.take_window_created();
                if window_created {
                    self.opening_until = Some(Instant::now() + WINDOW_OPENING_SETTLE);
                }
                let event_dirty = (window_created || activation_ready) && self.events.take_dirty();
                if window_created || event_dirty {
                    self.last_activity = Instant::now();
                }
                refresh_due(
                    window_created,
                    event_dirty,
                    self.last_refresh.elapsed()
                        >= fallback_refresh_interval(self.last_activity.elapsed())
                        || self
                            .observation_recheck
                            .is_some_and(|at| Instant::now() >= at),
                    activation_ready,
                )
            }
            && match tick_outputs.take() {
                Some(outputs) => self
                    .worker
                    .send(WorkerCommand::Action(WorkerAction::Retile, outputs)),
                None => self.worker.send_with_outputs(|outputs| {
                    WorkerCommand::Action(WorkerAction::Retile, outputs)
                }),
            }
        {
            self.last_refresh = Instant::now();
            if self
                .observation_recheck
                .is_some_and(|at| self.last_refresh >= at)
            {
                self.observation_recheck = None;
            }
        }
    }

    /// Dispatches the front pending user input to the worker if it is idle and not held by a
    /// Space slide. Called by both the 25 ms timer tick and the fast-path hotkey wake.
    pub(super) fn dispatch_pending_input(&mut self) {
        let mut outputs = None;
        self.dispatch_pending_input_with(&mut outputs);
    }

    fn dispatch_pending_input_with(&mut self, tick_outputs: &mut Option<macos::DisplayOutputs>) {
        if self.worker.is_busy() || (self.pending_inputs.is_empty() && !self.retile_before_input) {
            return;
        }
        let now = Instant::now();
        let mut hold_until = macos::last_mission_control()
            .map(|at| at + MISSION_CONTROL_SETTLE)
            .max(self.space_hold_until);
        let space_changed = macos::last_active_space_change();
        let space_gesture = macos::last_space_gesture();
        let mut held = self.pending_inputs.front().and_then(|input| {
            held_by_space_change(input, space_changed, space_gesture, hold_until, now)
        });
        // Focused-window commands have no Mission Control check on the worker;
        // probe live right before dispatching one whenever no existing hold
        // already blocks it (#869).
        if held.is_none()
            && self.pending_inputs.front().is_some_and(is_focused_command)
            && hold_until.is_none_or(|until| now >= until)
        {
            if tick_outputs.is_none() {
                *tick_outputs = macos::outputs().ok();
            }
            if tick_outputs
                .as_ref()
                .is_some_and(|outputs| macos::mission_control_active(&outputs.screens()))
            {
                hold_until = macos::last_mission_control()
                    .map(|at| at + MISSION_CONTROL_SETTLE)
                    .max(self.space_hold_until);
                held = self.pending_inputs.front().and_then(|input| {
                    held_by_space_change(input, space_changed, space_gesture, hold_until, now)
                });
            }
        }
        if held.is_some() {
            // A command on the focused window waits out the Space slide's
            // layout hold, or a desktop swipe's before macOS reports it, then
            // runs after a retile binds the arriving desktop's windows (#770, #777).
            self.retile_before_input = true;
        } else if self.retile_before_input {
            self.cancelled.store(false, Ordering::Release);
            let sent = match tick_outputs.take() {
                Some(outputs) => self
                    .worker
                    .send(WorkerCommand::Action(WorkerAction::Retile, outputs)),
                None => self.worker.send_with_outputs(|outputs| {
                    WorkerCommand::Action(WorkerAction::Retile, outputs)
                }),
            };
            if sent {
                self.retile_before_input = false;
                self.last_refresh = Instant::now();
            }
        } else if let Some(input) = self.pending_inputs.front().cloned() {
            self.cancelled.store(false, Ordering::Release);
            let is_gesture = matches!(input, QueuedInput::Gesture(_));
            let switch = switch_target(&input);
            let build = |outputs| match input {
                QueuedInput::Action(action) => WorkerCommand::Action(action, outputs),
                QueuedInput::Gesture(gesture) => WorkerCommand::Gesture(gesture, false, outputs),
            };
            let sent = match tick_outputs.take() {
                Some(outputs) => self.worker.send(build(outputs)),
                None => self.worker.send_with_outputs(build),
            };
            if sent {
                self.worker_gesture_in_flight = is_gesture;
                self.switch_in_flight = switch;
                self.pending_inputs.pop();
            }
        }
    }
}
