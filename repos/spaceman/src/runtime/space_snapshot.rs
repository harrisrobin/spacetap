use super::*;

/// An engine's settled tile bindings, layout tree and focus state when its
/// macOS Space leaves the screen (#826).
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct EngineSpaceSnapshot {
    pub(crate) slots: Vec<(crate::SlotId, PhysicalWindowId)>,
    pub(crate) layout: LayoutTree,
    pub(crate) insertion_focus: Option<crate::SlotId>,
    pub(crate) focus_order: Vec<crate::SlotId>,
}

impl Engine {
    /// Snapshot the workspace's settled tile bindings, layout tree and focus
    /// order when every slot is cleanly bound (#826).
    pub(crate) fn space_snapshot(&self) -> Option<EngineSpaceSnapshot> {
        let current = &self.model.workspace.slots;
        if current.is_empty() || self.layout.validate(current).is_err() {
            return None;
        }
        let mut slots = Vec::with_capacity(current.len());
        for slot in current {
            slots.push((slot.id, slot.bound_window()?.clone()));
        }
        Some(EngineSpaceSnapshot {
            slots,
            layout: self.layout.clone(),
            insertion_focus: self.insertion_focus,
            focus_order: self.focus_order.clone(),
        })
    }

    /// Commit a returning macOS Space's exact saved layout and slot bindings in
    /// place of re-inserting the same live windows as brand-new tiles (#826).
    pub(crate) fn accept_space_restore(
        &mut self,
        ticket: CycleTicket,
        observation: &NativeObservation,
        settings: &Settings,
        snapshot: EngineSpaceSnapshot,
    ) -> Result<Reconciliation, StaleCycle> {
        if self.pending != Some(ticket) || observation.cycle != ticket.cycle {
            return Err(StaleCycle {
                ticket,
                current_revision: self.revision,
            });
        }
        self.pending = None;
        self.evidence.non_tab_windows.clear();

        let restored_windows: std::collections::HashSet<_> =
            snapshot.slots.iter().map(|(_, window)| window).collect();
        let mut decisions = Vec::new();
        for existing in &self.model.workspace.slots {
            let window = existing.identity_window();
            if !restored_windows.contains(window) {
                decisions.push(crate::Decision::WindowRemoved {
                    slot: existing.id,
                    window: window.clone(),
                });
            }
        }
        for app_observation in &observation.applications {
            if let crate::AppObservation::Terminated { app } = app_observation {
                decisions.push(crate::Decision::ApplicationTerminated { app: app.clone() });
            }
        }
        for (slot_id, window) in &snapshot.slots {
            let already_bound = self
                .model
                .workspace
                .slots
                .iter()
                .any(|existing| existing.bound_window() == Some(window));
            if !already_bound {
                decisions.push(crate::Decision::WindowInserted {
                    slot: *slot_id,
                    window: window.clone(),
                });
            }
        }

        let slots: Vec<Slot> = snapshot
            .slots
            .into_iter()
            .map(|(id, window)| Slot {
                id,
                binding: crate::BindingState::Bound(window),
            })
            .collect();
        let min_next = slots
            .iter()
            .map(|slot| slot.id.0.saturating_add(1))
            .max()
            .unwrap_or(1);
        let next_slot_id = self.model.next_slot_id.max(min_next);
        let mut continuity = std::collections::HashMap::new();
        for app_observation in &observation.applications {
            if let crate::AppObservation::Complete {
                app,
                focused: Some(focused),
                ..
            } = app_observation
                && slots.iter().any(|slot| slot.belongs_to(&app.id))
            {
                continuity.insert(
                    app.id.clone(),
                    crate::model::AppContinuity {
                        previous_focused: Some(focused.clone()),
                    },
                );
            }
        }

        self.model = Model {
            workspace: crate::model::Workspace { slots },
            continuity,
            next_slot_id,
        };
        self.layout = snapshot.layout;
        self.fit = None;
        self.insertion_focus = snapshot
            .insertion_focus
            .filter(|&id| self.model.slot(id).is_some());
        self.focus_order = snapshot.focus_order;
        self.prune_focus_order();
        debug_assert!(self.model.validate().is_ok());
        debug_assert!(self.layout.validate(&self.model.workspace.slots).is_ok());

        let placements = placements_for(self.display_layout(), &self.model, settings);
        let result = Reconciliation {
            model: self.model.clone(),
            placements,
            decisions,
        };
        self.evidence.previous_frames.clear();
        self.evidence.record(observation, &result);
        Ok(result)
    }
}
