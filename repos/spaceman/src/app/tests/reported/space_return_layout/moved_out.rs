//! #887: moving one tile to another desktop in Mission Control and leaving
//! before the source desktop retiles keeps the remaining tiles' order when
//! returning, as if the moved tile had closed.
//! Reported by @coygeek.

use super::*;

#[test]
fn tile_moved_to_arriving_desktop_keeps_remaining_order_on_return() {
    for trackpad in [true, false] {
        check_moved_out_round_trip(trackpad);
    }
}

fn check_moved_out_round_trip(trackpad: bool) {
    let mut rig = setup_826();
    let displays = builtin_display();
    let cancelled = AtomicBool::new(false);

    // `a2` (lower left) was dropped onto the other desktop in Mission
    // Control; Desktop 1 never retiled before the slide away, so the arriving
    // desktop shows `a2` still bound beside the departing tiles' layout.
    let a2_frame = rig.rt.backend.frames[&rig.a2];
    transition_to_desktop(
        &mut rig.rt,
        &[rig.a1.clone(), rig.b1.clone()],
        Some(&rig.a2),
        vec![
            app_obs(
                "com.example.AppA",
                &rig.a1.app,
                Some(&rig.a2),
                &[(&rig.a2, a2_frame)],
            ),
            app_obs("com.example.AppB", &rig.b1.app, None, &[]),
        ],
        std::slice::from_ref(&rig.a2),
        trackpad,
    );
    assert_eq!(
        rig.rt.workspaces.engine(WorkspaceId::ONE).bound_windows(),
        vec![rig.a2.clone()],
        "trackpad: {trackpad}"
    );
    for _ in 0..3 {
        rig.rt.backend.advance(Duration::from_secs(1));
        rig.rt.cycle(displays.clone(), &cancelled).unwrap();
    }

    let (a1_f, b1_f) = (
        rig.rt.backend.frames[&rig.a1],
        rig.rt.backend.frames[&rig.b1],
    );
    transition_to_desktop(
        &mut rig.rt,
        std::slice::from_ref(&rig.a2),
        Some(&rig.b1),
        vec![
            app_obs("com.example.AppA", &rig.a1.app, None, &[(&rig.a1, a1_f)]),
            app_obs(
                "com.example.AppB",
                &rig.b1.app,
                Some(&rig.b1),
                &[(&rig.b1, b1_f)],
            ),
        ],
        &[rig.a1.clone(), rig.b1.clone()],
        trackpad,
    );
    for _ in 0..3 {
        rig.rt.backend.advance(Duration::from_secs(1));
        rig.rt.cycle(displays.clone(), &cancelled).unwrap();
    }

    assert_eq!(
        rig.rt.workspaces.engine(WorkspaceId::ONE).bound_windows(),
        vec![rig.a1.clone(), rig.b1.clone()],
        "trackpad: {trackpad}"
    );
    assert_eq!(
        rig.rt.backend.frames[&rig.a1], FULL_LEFT,
        "trackpad: {trackpad}"
    );
    assert_eq!(
        rig.rt.backend.frames[&rig.b1], FULL_RIGHT,
        "trackpad: {trackpad}"
    );
}
