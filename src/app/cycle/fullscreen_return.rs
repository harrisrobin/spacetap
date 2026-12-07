//! Keeping a tile's place while its window visits macOS native fullscreen (#874).
//!
//! A window in native fullscreen lives on its own Space, so observation skips
//! it and its slot is released once the omission settles. Leaving fullscreen
//! adopts the window again; without remembering where it was, it is inserted
//! like a new window, beside the focused tile, and a side-by-side pair can come
//! back stacked or swapped. Right before a cycle releases a tile whose window
//! macOS confirms is in native fullscreen, its split position relative to its
//! neighbors is kept in memory; when that same window is adopted again on that
//! workspace, it returns to that position. Nothing is persisted.

use super::*;
use crate::window_memory::RememberedTile;

/// At most this many windows' positions are kept at once.
const MAX_REMEMBERED: usize = 32;

#[derive(Default)]
pub(in crate::app) struct FullscreenTiles {
    by_window: HashMap<crate::PhysicalWindowId, (WorkspaceId, RememberedTile)>,
}

impl FullscreenTiles {
    pub(in crate::app) fn clear(&mut self) {
        self.by_window.clear();
    }

    pub(in crate::app) fn forget_workspace(&mut self, workspace: WorkspaceId) {
        self.by_window.retain(|_, (owner, _)| *owner != workspace);
    }

    pub(in crate::app) fn forget_window(&mut self, window: &crate::PhysicalWindowId) {
        self.by_window.remove(window);
    }

    /// The remembered position of `window`, released from `workspace`.
    pub(super) fn tile_for(
        &self,
        window: &crate::PhysicalWindowId,
        workspace: WorkspaceId,
    ) -> Option<&RememberedTile> {
        self.by_window
            .get(window)
            .filter(|(owner, _)| *owner == workspace)
            .map(|(_, tile)| tile)
    }
}

impl<B: WorkspaceBackend> WorkspaceRuntime<B> {
    pub(super) fn accept_scoped_observation(
        &mut self,
        workspace: WorkspaceId,
        ticket: crate::CycleTicket,
        scoped_observation: &crate::NativeObservation,
        settings: &Settings,
        non_tab_windows: HashSet<crate::PhysicalWindowId>,
    ) -> Result<crate::Reconciliation, String> {
        let recalled_tiles: HashMap<crate::PhysicalWindowId, RememberedTile> = scoped_observation
            .applications
            .iter()
            .filter_map(|app| match app {
                crate::AppObservation::Complete { windows, .. } => Some(windows),
                _ => None,
            })
            .flatten()
            .filter_map(|window| {
                Some((
                    window.id.clone(),
                    self.recalled_tile(&window.id, workspace)?,
                ))
            })
            .collect();
        let known_bundles: HashMap<AppInstanceId, String> = if recalled_tiles.is_empty() {
            HashMap::new()
        } else {
            self.workspaces
                .engine(workspace)
                .model()
                .workspace
                .slots
                .iter()
                .filter_map(|slot| {
                    let app = &slot.identity_window().app;
                    Some((app.clone(), self.bundle_id(app)?.to_owned()))
                })
                .collect()
        };
        let engine = self.workspaces.engine_mut(workspace);
        engine.set_non_tab_windows(non_tab_windows);
        engine.set_recalled_tiles(recalled_tiles, known_bundles);
        engine
            .accept(ticket, scoped_observation, settings)
            .map_err(|error| format!("stale workspace cycle: {error:?}"))
    }

    /// Where `window`, joining `workspace` in this cycle, should be tiled: its
    /// relaunch placement, or the place it left for native fullscreen.
    pub(super) fn recalled_tile(
        &self,
        window: &crate::PhysicalWindowId,
        workspace: WorkspaceId,
    ) -> Option<RememberedTile> {
        let Some(recalled) = self.memory.recalled(window) else {
            let fullscreen = &self.space_transition.departed_layouts.fullscreen_tiles;
            return fullscreen.tile_for(window, workspace).cloned();
        };
        (recalled.workspace == workspace && !recalled.floating)
            .then(|| recalled.tile.clone())
            .flatten()
    }

    /// Before reconciling `workspace`: the split positions of its bound tiles
    /// that `observation` no longer lists and whose windows are in native
    /// fullscreen, in case this cycle releases them.
    pub(super) fn native_fullscreen_positions(
        &mut self,
        workspace: WorkspaceId,
        observation: &crate::NativeObservation,
    ) -> Vec<(crate::PhysicalWindowId, RememberedTile)> {
        // Only a complete snapshot that omits a window can release its tile;
        // an unavailable or terminated app's tiles are held this cycle, so
        // probing them would only cost an Accessibility query each.
        let mut complete_apps: HashSet<&crate::AppInstanceId> = HashSet::new();
        let mut observed: HashSet<&crate::PhysicalWindowId> = HashSet::new();
        for app in &observation.applications {
            if let crate::AppObservation::Complete { app, windows, .. } = app {
                complete_apps.insert(&app.id);
                observed.extend(windows.iter().map(|window| &window.id));
            }
        }
        let slots = &self.workspaces.engine(workspace).model().workspace.slots;
        if slots.len() < 2 {
            return Vec::new();
        }
        let missing: Vec<(crate::SlotId, crate::PhysicalWindowId)> = slots
            .iter()
            .filter_map(|slot| {
                let window = slot.bound_window()?;
                (complete_apps.contains(&window.app) && !observed.contains(window))
                    .then(|| (slot.id, window.clone()))
            })
            .collect();
        let missing: Vec<_> = missing
            .into_iter()
            .filter(|(_, window)| self.backend.confirms_native_fullscreen(window))
            .collect();
        if missing.is_empty() {
            return Vec::new();
        }
        let engine = self.workspaces.engine(workspace);
        let slot_bundles: HashMap<crate::SlotId, &str> = engine
            .model()
            .workspace
            .slots
            .iter()
            .filter_map(|slot| Some((slot.id, self.bundle_id(&slot.identity_window().app)?)))
            .collect();
        missing
            .into_iter()
            .filter_map(|(slot, window)| {
                let tile = engine.layout().remember_tile(slot, &slot_bundles)?;
                Some((window, tile))
            })
            .collect()
    }

    /// After reconciling `workspace`: keep the positions of tiles this cycle
    /// released for native fullscreen, and drop those of windows that are
    /// tiled again anywhere.
    pub(super) fn settle_native_fullscreen_positions(
        &mut self,
        workspace: WorkspaceId,
        before: Vec<(crate::PhysicalWindowId, RememberedTile)>,
        server_frames: Option<&HashMap<u32, crate::Rect>>,
    ) {
        let workspaces = &self.workspaces;
        let tiles = &mut self.space_transition.departed_layouts.fullscreen_tiles;
        // A window tiled again has its place back; one the window server no
        // longer knows has closed.
        tiles.by_window.retain(|window, _| {
            workspaces.workspace_of(window).is_none()
                && server_frames.is_none_or(|frames| frames.contains_key(&window.window_id))
        });
        for (window, tile) in before {
            if workspaces.workspace_of(&window).is_some() {
                continue;
            }
            if tiles.by_window.len() >= MAX_REMEMBERED && !tiles.by_window.contains_key(&window) {
                continue;
            }
            log_event!(
                "native fullscreen: keeping {:?}'s tile position on workspace {} until it returns",
                window,
                workspace
            );
            tiles.by_window.insert(window, (workspace, tile));
        }
    }
}
