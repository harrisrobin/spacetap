//! A switch parks and restores in batches (#628): one `parked-windows.json`
//! write per side however many windows move, with every outgoing recovery
//! frame durable before the first window leaves the screen.

use super::*;

fn target() -> WorkspaceId {
    WorkspaceId::new(2).unwrap()
}

struct Switch {
    runtime: WorkspaceRuntime<FakeBackend>,
    outgoing: Vec<crate::PhysicalWindowId>,
    incoming: Vec<crate::PhysicalWindowId>,
}

/// Workspace 1 shows `outgoing` windows; workspace 2 holds `incoming`
/// parked ones.
fn fixture(outgoing: u32, incoming: u32) -> Switch {
    let outgoing: Vec<_> = (0..outgoing).map(|n| window(10 + n)).collect();
    let incoming: Vec<_> = (0..incoming).map(|n| window(40 + n)).collect();
    let mut backend = FakeBackend::default();
    let mut parked = HashMap::new();
    for (n, window) in (0..).zip(&outgoing) {
        backend.frames.insert(window.clone(), frame(40 + 20 * n));
    }
    for (n, window) in (0..).zip(&incoming) {
        let normal = frame(60 + 20 * n);
        backend
            .frames
            .insert(window.clone(), main_parked_frame(normal));
        parked.insert(window.clone(), normal);
    }
    let mut runtime = runtime_with_parked(backend, parked);
    for window in &outgoing {
        bind(&mut runtime, WorkspaceId::ONE, window);
    }
    for window in &incoming {
        bind(&mut runtime, target(), window);
    }
    runtime.backend.calls.clear();
    Switch {
        runtime,
        outgoing,
        incoming,
    }
}

fn persists(runtime: &WorkspaceRuntime<FakeBackend>) -> usize {
    runtime
        .backend
        .calls
        .iter()
        .filter(|call| **call == BackendCall::Persist)
        .count()
}

fn moved(runtime: &WorkspaceRuntime<FakeBackend>, window: &crate::PhysicalWindowId) -> bool {
    runtime
        .backend
        .calls
        .iter()
        .any(|call| matches!(call, BackendCall::SetPosition(moved, _) if moved == window))
}

#[test]
fn a_switch_writes_parked_windows_once_per_side_however_many_windows_move() {
    for windows in [1, 3, 6] {
        let Switch {
            mut runtime,
            outgoing,
            incoming,
        } = fixture(windows, windows);

        runtime
            .switch(target(), outputs(), &AtomicBool::new(false))
            .unwrap();

        assert_eq!(
            runtime.workspaces.active_for(&DisplaySelector::Main),
            Some(target())
        );
        assert!(
            outgoing
                .iter()
                .all(|window| runtime.parked.contains_key(window))
        );
        assert!(
            incoming
                .iter()
                .all(|window| !runtime.parked.contains_key(window))
        );
        // One write retires every incoming record, one records every outgoing one.
        assert_eq!(persists(&runtime), 2, "{windows} window(s) a side");
        let persisted: HashSet<_> = runtime.backend.persisted.keys().cloned().collect();
        assert_eq!(persisted, outgoing.iter().cloned().collect());
    }
}

#[test]
fn every_outgoing_recovery_frame_is_durable_before_the_first_window_moves() {
    let Switch {
        mut runtime,
        outgoing,
        ..
    } = fixture(3, 0);
    let normals: Vec<_> = outgoing
        .iter()
        .map(|window| runtime.backend.frames[window])
        .collect();

    runtime
        .switch(target(), outputs(), &AtomicBool::new(false))
        .unwrap();

    let calls = &runtime.backend.calls;
    let first_park = calls
        .iter()
        .position(
            |call| matches!(call, BackendCall::SetPosition(window, _) if outgoing.contains(window)),
        )
        .unwrap();
    let persist_positions: Vec<_> = calls
        .iter()
        .enumerate()
        .filter(|(_, call)| **call == BackendCall::Persist)
        .map(|(index, _)| index)
        .collect();
    // The only write comes before any park, so it already holds every frame.
    assert_eq!(persist_positions.len(), 1);
    assert!(persist_positions[0] < first_park);
    for (window, normal) in outgoing.iter().zip(normals) {
        assert_eq!(runtime.backend.persisted.get(window), Some(&normal));
        assert!(moved(&runtime, window));
    }
}

#[test]
fn an_outgoing_batch_that_cannot_persist_moves_nothing_and_keeps_the_workspace() {
    let Switch {
        mut runtime,
        outgoing,
        ..
    } = fixture(3, 0);
    let before: Vec<_> = outgoing
        .iter()
        .map(|window| runtime.backend.frames[window])
        .collect();
    runtime.backend.fail_persist = true;

    let Err(error) = runtime.switch(target(), outputs(), &AtomicBool::new(false)) else {
        panic!("the switch went through");
    };

    assert!(error.contains("could not be parked"), "{error}");
    assert_eq!(
        runtime.workspaces.active_for(&DisplaySelector::Main),
        Some(WorkspaceId::ONE)
    );
    for (window, frame) in outgoing.iter().zip(before) {
        assert!(!moved(&runtime, window));
        assert!(!runtime.parked.contains_key(window));
        assert_eq!(runtime.backend.frames[window], frame);
    }
    assert!(runtime.backend.persisted.is_empty());
}

#[test]
fn a_park_that_fails_mid_batch_brings_every_outgoing_window_back_and_leaves_no_record() {
    let Switch {
        mut runtime,
        outgoing,
        ..
    } = fixture(3, 0);
    let before: Vec<_> = outgoing
        .iter()
        .map(|window| runtime.backend.frames[window])
        .collect();
    runtime.backend.refuses_parking.insert(outgoing[1].clone());

    let Err(error) = runtime.switch(target(), outputs(), &AtomicBool::new(false)) else {
        panic!("the switch went through");
    };

    assert!(error.contains("could not be parked"), "{error}");
    assert_eq!(
        runtime.workspaces.active_for(&DisplaySelector::Main),
        Some(WorkspaceId::ONE)
    );
    for (window, frame) in outgoing.iter().zip(before) {
        assert!(!runtime.parked.contains_key(window), "{window:?}");
        assert_eq!(runtime.backend.frames[window], frame, "{window:?}");
    }
    // The window after the failure was never moved, and its record is gone
    // from disk too.
    assert!(!moved(&runtime, &outgoing[2]));
    assert!(runtime.backend.persisted.is_empty());
}

#[test]
fn a_switch_cancelled_mid_park_restores_the_moved_and_forgets_the_unmoved() {
    let Switch {
        mut runtime,
        outgoing,
        ..
    } = fixture(3, 0);
    let before: Vec<_> = outgoing
        .iter()
        .map(|window| runtime.backend.frames[window])
        .collect();
    let cancelled = Arc::new(AtomicBool::new(false));
    runtime.backend.cancel_on_position = Some(cancelled.clone());

    let Err(error) = runtime.switch(target(), outputs(), &cancelled) else {
        panic!("the switch went through");
    };

    assert!(error.contains("cancelled"), "{error}");
    for (window, frame) in outgoing.iter().zip(before) {
        assert!(!runtime.parked.contains_key(window), "{window:?}");
        assert_eq!(runtime.backend.frames[window], frame, "{window:?}");
    }
    assert!(!moved(&runtime, &outgoing[1]));
    assert!(!moved(&runtime, &outgoing[2]));
    assert!(runtime.backend.persisted.is_empty());
}

/// A restore whose removal cannot be persisted keeps its recovery record:
/// metadata leaves only once its removal is durable. The switch rolls back
/// and the outgoing workspace never moves.
#[test]
fn an_incoming_batch_whose_removal_cannot_persist_keeps_every_record() {
    let Switch {
        mut runtime,
        outgoing,
        incoming,
    } = fixture(2, 3);
    runtime.backend.fail_persist = true;

    let Err(error) = runtime.switch(target(), outputs(), &AtomicBool::new(false)) else {
        panic!("the switch went through");
    };

    assert!(error.contains("did not finish restoring"), "{error}");
    assert_eq!(
        runtime.workspaces.active_for(&DisplaySelector::Main),
        Some(WorkspaceId::ONE)
    );
    for window in &incoming {
        assert!(runtime.parked.contains_key(window), "{window:?}");
    }
    for window in &outgoing {
        assert!(!moved(&runtime, window));
        assert!(!runtime.parked.contains_key(window));
    }
}

/// The incoming windows are confirmed together: a window the window server
/// does not show yet stays recorded while the others retire in one write.
#[test]
fn incoming_windows_that_have_not_arrived_keep_their_records_until_they_do() {
    let Switch {
        mut runtime,
        incoming,
        ..
    } = fixture(1, 3);
    let lagging = incoming[1].clone();
    let parked_at = runtime.backend.frames[&lagging];
    runtime
        .backend
        .server_frames
        .insert(lagging.clone(), parked_at);
    // Only `lagging` has a window-server frame of its own, and it lags.
    runtime.backend.frozen_server_frames = true;
    let confirmed: Vec<_> = incoming
        .iter()
        .filter(|window| **window != lagging)
        .cloned()
        .collect();

    let batch = runtime.restore_incoming(&incoming, &AtomicBool::new(false));

    assert_eq!(batch.done, incoming);
    assert!(batch.stopped.is_none());
    assert!(runtime.parked.contains_key(&lagging));
    assert!(
        confirmed
            .iter()
            .all(|window| !runtime.parked.contains_key(window))
    );
    assert_eq!(persists(&runtime), 1);
    assert!(runtime.backend.persisted.contains_key(&lagging));
}

/// #844: a parked float that Accessibility reports gone while the window
/// server still lists it used to roll back every switch to its workspace.
/// The switch now goes ahead without it, and its recovery frame stays (#328).
#[test]
fn an_unreachable_parked_float_no_longer_blocks_its_workspace() {
    let Switch {
        mut runtime,
        outgoing,
        incoming,
    } = fixture(1, 1);
    let stuck = window(70);
    let normal = frame(200);
    // Listed by the window server, unreachable through Accessibility.
    runtime
        .backend
        .server_frames
        .insert(stuck.clone(), main_parked_frame(normal));
    assert!(runtime.mark_parked(stuck.clone(), normal));
    runtime.workspaces.own_floating(stuck.clone(), target());

    runtime
        .switch(target(), outputs(), &AtomicBool::new(false))
        .unwrap();

    assert_eq!(
        runtime.workspaces.active_for(&DisplaySelector::Main),
        Some(target())
    );
    assert!(!runtime.parked.contains_key(&incoming[0]));
    assert!(runtime.parked.contains_key(&outgoing[0]));
    assert_eq!(runtime.parked.get(&stuck), Some(&normal));
    assert_eq!(runtime.backend.persisted.get(&stuck), Some(&normal));
    assert_eq!(
        runtime.workspaces.floating_workspace_of(&stuck),
        Some(target())
    );
    // The attempt is recorded, so cycles retry it at the restore throttle
    // rather than writing to it every cycle.
    assert!(runtime.parked.last_write(&stuck).is_some());
}

/// #844: leaving that workspace again keeps the unreachable float parked on
/// it. Forgetting it as closed would leave its recovery entry unowned, and
/// every cycle would stop at "Recovery pending" until Accessibility found it.
#[test]
fn leaving_a_workspace_with_an_unreachable_parked_float_keeps_it_there() {
    let Switch { mut runtime, .. } = fixture(1, 1);
    let stuck = window(70);
    let normal = frame(200);
    runtime
        .backend
        .server_frames
        .insert(stuck.clone(), main_parked_frame(normal));
    assert!(runtime.mark_parked(stuck.clone(), normal));
    runtime.workspaces.own_floating(stuck.clone(), target());
    let cancelled = AtomicBool::new(false);

    runtime.switch(target(), outputs(), &cancelled).unwrap();
    runtime
        .switch(WorkspaceId::ONE, outputs(), &cancelled)
        .unwrap();

    assert_eq!(
        runtime.workspaces.active_for(&DisplaySelector::Main),
        Some(WorkspaceId::ONE)
    );
    assert_eq!(
        runtime.workspaces.floating_workspace_of(&stuck),
        Some(target())
    );
    assert_eq!(runtime.parked.get(&stuck), Some(&normal));
    assert_eq!(runtime.backend.persisted.get(&stuck), Some(&normal));
    // The fake has no observation to offer, so the cycle may stop later, but
    // never at the unowned-recovery check that runs before observing.
    if let Err(error) = runtime.cycle(outputs(), &cancelled) {
        assert!(!error.contains("Recovery pending"), "{error}");
    }
}

/// #844: an unreachable parked *tile* still has to be laid out, so the switch
/// to its workspace rolls back as before; it keeps its recovery frame and its
/// workspace, and the workspace that was showing stays.
#[test]
fn an_unreachable_parked_tile_still_rolls_its_switch_back() {
    let Switch {
        mut runtime,
        outgoing,
        ..
    } = fixture(1, 0);
    let stuck = window(70);
    let normal = frame(200);
    runtime
        .backend
        .server_frames
        .insert(stuck.clone(), main_parked_frame(normal));
    assert!(runtime.mark_parked(stuck.clone(), normal));
    bind(&mut runtime, target(), &stuck);
    // Laying out the unreachable tile reports it gone, as Accessibility does.
    runtime.backend.managed_outcome = Some(macos::ApplyOutcome::Gone);

    assert!(
        runtime
            .switch(target(), outputs(), &AtomicBool::new(false))
            .is_err()
    );

    assert_eq!(
        runtime.workspaces.active_for(&DisplaySelector::Main),
        Some(WorkspaceId::ONE)
    );
    assert!(!runtime.parked.contains_key(&outgoing[0]));
    assert_eq!(runtime.workspaces.workspace_of(&stuck), Some(target()));
    assert_eq!(runtime.parked.get(&stuck), Some(&normal));
    assert_eq!(runtime.backend.persisted.get(&stuck), Some(&normal));
}
