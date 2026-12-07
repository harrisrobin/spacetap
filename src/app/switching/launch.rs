//! Workspace switch + app launch (`[[workspaces]] launch = "<bundle_id>"`).
//!
//! Pressing a workspace's shortcut (`Option+<ws>` or `spaceman ctl switch <ws>`) switches
//! immediately, focuses the configured app's window when one is already live on that
//! workspace, and otherwise launches the app when it has no live windows anywhere — debounced
//! per `(workspace, bundle_id)` and armed with a short-lived pending route so the arriving
//! window lands on that workspace even without a separate `[[rules]]` entry.

use super::super::commands::{CommandOrigin, WorkspaceFocusOutcome};
use super::*;

/// Suppresses repeat launch calls while an app is still starting up.
pub(in crate::app) const LAUNCH_DEBOUNCE: Duration = Duration::from_millis(1500);
/// How long a workspace-triggered launch routes the app's arriving initial window.
pub(in crate::app) const LAUNCH_ROUTE_TIMEOUT: Duration = Duration::from_secs(15);

pub(in crate::app) type CachedServerFrames = Option<Option<HashMap<u32, crate::Rect>>>;

#[derive(Clone, Debug)]
pub(in crate::app) struct PendingLaunch {
    pub(in crate::app) workspace: WorkspaceId,
    pub(in crate::app) launched_at: Instant,
    pub(in crate::app) satisfied: bool,
}

impl<B: WorkspaceBackend> WorkspaceRuntime<B> {
    pub(in crate::app) fn switch_workspace(
        &mut self,
        workspace: WorkspaceId,
        outputs: macos::DisplayOutputs,
        cancelled: &AtomicBool,
        origin: CommandOrigin,
    ) -> Result<CycleStatus, WorkerError> {
        let prior = self.active_always_on_choice();
        let workspace = self.resolve_switch_workspace(workspace, &outputs);
        let launch_bundle = self
            .config
            .workspace_launch(workspace.canonical())
            .map(str::to_owned);
        let focus_before = self.current_focus();
        let was_focused_on_workspace = focus_before
            .as_ref()
            .is_some_and(|window| self.workspaces.workspace_of_any(window) == Some(workspace));
        let saved_intent = self.workspaces.focus_intent(workspace);
        if !was_focused_on_workspace && let Some(bundle_id) = &launch_bundle {
            let allow_parked = !self.is_visible(workspace, &outputs);
            let mut pre_switch_frames = None;
            let candidates = self.live_bundle_windows_on(
                workspace,
                bundle_id,
                allow_parked,
                &mut pre_switch_frames,
            );
            if let Some(first) = candidates.first() {
                let remembered_matches = self
                    .workspaces
                    .preferred_float_focus(workspace)
                    .or_else(|| self.workspaces.preferred_focus(workspace))
                    .is_some_and(|window| candidates.contains(&window));
                if !remembered_matches {
                    self.workspaces.remember_focus(workspace, first);
                }
            }
        }
        let status = match self.switch_with(
            workspace,
            outputs.clone(),
            cancelled,
            RepeatSwitch::CycleFocus,
            origin,
        ) {
            Ok(status) => status,
            Err(error) => {
                self.workspaces
                    .restore_focus_intent(workspace, saved_intent);
                return Err(error);
            }
        };
        self.note_workspace_choice(workspace, &outputs, prior);
        if let Some(bundle_id) = launch_bundle {
            self.activate_or_launch_for_workspace(
                workspace,
                &bundle_id,
                was_focused_on_workspace,
                focus_before.as_ref(),
                origin,
                &outputs,
            )?;
        }
        Ok(status)
    }

    fn activate_or_launch_for_workspace(
        &mut self,
        workspace: WorkspaceId,
        bundle_id: &str,
        was_focused_on_workspace: bool,
        focus_before: Option<&crate::PhysicalWindowId>,
        origin: CommandOrigin,
        outputs: &macos::DisplayOutputs,
    ) -> Result<(), String> {
        let mut server_frames: CachedServerFrames = None;
        let live_on_workspace =
            self.live_bundle_windows_on(workspace, bundle_id, false, &mut server_frames);
        if let Some(target) = live_on_workspace.first().cloned() {
            if self.bundle_holds_route(bundle_id) {
                self.satisfy_pending_launch(bundle_id);
            }
            let current = self.current_focus();
            if current
                .as_ref()
                .is_some_and(|window| live_on_workspace.contains(window))
            {
                return Ok(());
            }
            if was_focused_on_workspace && current.as_ref() != focus_before {
                // Repeat press stepped through the workspace's tiles; keep that step.
                return Ok(());
            }
            let reported = self.backend.focused_window();
            if self.request_focus(&target, [reported]) {
                self.workspaces.remember_focus(workspace, &target);
                self.focus.settle_fullscreen(workspace);
                let output = output_for(&self.workspaces, workspace, outputs);
                self.follow_pointer_for_workspace(
                    origin,
                    workspace,
                    output,
                    WorkspaceFocusOutcome::Focused(target),
                    outputs,
                );
                self.persist_workspace_state_if_changed()?;
            }
            return Ok(());
        }

        if self.bundle_has_live_window(bundle_id, &mut server_frames) {
            return Ok(());
        }

        let key = bundle_id.to_ascii_lowercase();
        let now = self.backend.now();
        if self.pending_launches.get(&key).is_some_and(|pending| {
            pending.workspace == workspace
                && now.saturating_duration_since(pending.launched_at) < LAUNCH_DEBOUNCE
        }) {
            log_event!("switch launch debounced: {bundle_id} for workspace {workspace}");
            return Ok(());
        }
        if self.backend.launch_application(bundle_id) {
            log_event!("switch launch: {bundle_id} for workspace {workspace}");
            self.pending_launches.insert(
                key,
                PendingLaunch {
                    workspace,
                    launched_at: now,
                    satisfied: false,
                },
            );
        }
        Ok(())
    }

    /// The workspace a recent `launch` switch armed for `bundle_id`'s arriving initial window.
    pub(in crate::app) fn pending_launch_workspace(&self, bundle_id: &str) -> Option<WorkspaceId> {
        let pending = self.pending_launches.get(&bundle_id.to_ascii_lowercase())?;
        let now = self.backend.now();
        if pending.satisfied
            || now.saturating_duration_since(pending.launched_at) >= LAUNCH_ROUTE_TIMEOUT
            || !self.workspaces.is_enabled(pending.workspace)
            || !self
                .scope
                .manages_selector(self.workspaces.assignment(pending.workspace))
        {
            return None;
        }
        Some(pending.workspace)
    }

    /// Marks `bundle_id`'s pending launch satisfied once a non-splash window claims it.
    pub(in crate::app) fn satisfy_pending_launch(&mut self, bundle_id: &str) {
        if let Some(pending) = self
            .pending_launches
            .get_mut(&bundle_id.to_ascii_lowercase())
        {
            pending.satisfied = true;
        }
    }

    /// Marks pending launches satisfied once their app holds a route, and drops expired entries.
    pub(in crate::app) fn settle_pending_launches(&mut self) {
        if self.pending_launches.is_empty() {
            return;
        }
        let now = self.backend.now();
        let keep_for = LAUNCH_ROUTE_TIMEOUT.max(LAUNCH_DEBOUNCE);
        let keys: Vec<String> = self.pending_launches.keys().cloned().collect();
        for key in keys {
            let holds_route = self.bundle_holds_route(&key);
            let Some(pending) = self.pending_launches.get_mut(&key) else {
                continue;
            };
            if holds_route {
                pending.satisfied = true;
            }
            let expired = if pending.satisfied {
                now.saturating_duration_since(pending.launched_at) >= LAUNCH_DEBOUNCE
            } else {
                now.saturating_duration_since(pending.launched_at) >= keep_for
            };
            if expired {
                self.pending_launches.remove(&key);
            }
        }
    }

    fn bundle_holds_route(&self, bundle_id: &str) -> bool {
        self.memory.bundles.iter().any(|(app, known)| {
            known.eq_ignore_ascii_case(bundle_id) && self.workspaces.app_holds_route(app)
        })
    }

    fn live_bundle_windows_on(
        &mut self,
        workspace: WorkspaceId,
        bundle_id: &str,
        allow_parked: bool,
        server_frames: &mut CachedServerFrames,
    ) -> Vec<crate::PhysicalWindowId> {
        if self.workspaces.windows(workspace).is_empty() {
            return Vec::new();
        }
        let candidates = if allow_parked {
            let mut windows = self.workspaces.windows(workspace);
            let onscreen = self.backend.onscreen_window_frames();
            windows.retain(|window| {
                let not_set_aside = onscreen
                    .as_ref()
                    .is_some_and(|frames| frames.contains_key(&window.window_id))
                    || !self.backend.confirms_set_aside(window);
                let reachable = !self.parked.contains_key(window)
                    || !matches!(
                        self.backend.frame(window),
                        Err(macos::WindowAccessError::Gone)
                    );
                not_set_aside && reachable
            });
            windows
        } else {
            self.shown_focus_candidates(workspace)
        };
        candidates
            .into_iter()
            .filter(|window| {
                self.window_matches_bundle(window, bundle_id)
                    && self.window_is_alive(window, server_frames)
            })
            .collect()
    }

    fn bundle_has_live_window(
        &mut self,
        bundle_id: &str,
        server_frames: &mut CachedServerFrames,
    ) -> bool {
        for other in WorkspaceId::all_slots() {
            if !self.workspaces.is_enabled(other) {
                continue;
            }
            for window in self.workspaces.windows(other) {
                if self.window_matches_bundle(&window, bundle_id)
                    && self.window_is_alive(&window, server_frames)
                {
                    return true;
                }
            }
        }
        let scratchpad = self.workspaces.scratchpad();
        for entry in scratchpad.entries() {
            if self.window_matches_bundle(&entry.window, bundle_id)
                && self.window_is_alive(&entry.window, server_frames)
            {
                return true;
            }
        }
        false
    }

    fn window_matches_bundle(&mut self, window: &crate::PhysicalWindowId, bundle_id: &str) -> bool {
        if let Some(known) = self.bundle_id(&window.app) {
            return known.eq_ignore_ascii_case(bundle_id);
        }
        let Some(probe) = self.backend.window_rule_probe(window) else {
            return false;
        };
        let matched = probe.bundle_id.eq_ignore_ascii_case(bundle_id);
        if !probe.bundle_id.is_empty() && probe.bundle_id != "unknown" {
            self.memory
                .bundles
                .entry(window.app.clone())
                .or_insert(probe.bundle_id);
        }
        matched
    }

    pub(in crate::app) fn window_is_alive(
        &mut self,
        window: &crate::PhysicalWindowId,
        server_frames: &mut CachedServerFrames,
    ) -> bool {
        let in_server = server_frames
            .get_or_insert_with(|| self.backend.window_server_frames())
            .as_ref()
            .map(|frames| frames.contains_key(&window.window_id));
        if in_server == Some(false) {
            return false;
        }
        if !self.backend.is_process_running(&window.app) && in_server != Some(true) {
            return false;
        }
        in_server.unwrap_or_else(|| {
            !matches!(
                self.backend.frame(window),
                Err(macos::WindowAccessError::Gone)
            )
        })
    }
}
