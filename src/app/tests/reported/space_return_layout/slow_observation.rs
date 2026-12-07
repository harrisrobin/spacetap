//! #860: a cycle that starts inside the arrival window after a desktop swipe
//! but whose Accessibility snapshot takes longer than that window still saves
//! the departing layout and restores it on return, so tiles never swap sides.
//! Reported by @coygeek.

use super::*;

const SLOW_SNAPSHOT: Duration = Duration::from_millis(2500);

#[test]
fn slow_observation_on_departure_or_return_keeps_tile_order() {
    for slow_departure in [true, false] {
        for trackpad in [true, false] {
            check_slow_round_trip(slow_departure, trackpad);
        }
    }
}

fn check_slow_round_trip(slow_departure: bool, trackpad: bool) {
    let mut rig = setup_826();
    let displays = builtin_display();
    let cancelled = AtomicBool::new(false);
    let layout = rig.rt.workspaces.engine(WorkspaceId::ONE).layout().clone();
    let case = format!("slow departure: {slow_departure}, trackpad: {trackpad}");

    if slow_departure {
        rig.rt.backend.snapshot_delay = SLOW_SNAPSHOT;
    }
    swipe_to_c1(&mut rig, trackpad);
    rig.rt.backend.snapshot_delay = Duration::ZERO;
    assert_eq!(
        rig.rt.workspaces.workspace_of(&rig.c1),
        Some(WorkspaceId::ONE),
        "{case}"
    );
    assert_eq!(rig.rt.backend.frames[&rig.c1], BUILTIN, "{case}");
    rig.rt.backend.advance(Duration::from_secs(3));
    rig.rt.cycle(displays.clone(), &cancelled).unwrap();

    if !slow_departure {
        rig.rt.backend.snapshot_delay = SLOW_SNAPSHOT;
    }
    swipe_back_all(&mut rig, trackpad);
    rig.rt.backend.snapshot_delay = Duration::ZERO;
    for _ in 0..3 {
        rig.rt.backend.advance(Duration::from_secs(1));
        rig.rt.cycle(displays.clone(), &cancelled).unwrap();
    }

    assert_eq!(rig.rt.backend.frames[&rig.a1], UPPER_LEFT, "{case}");
    assert_eq!(rig.rt.backend.frames[&rig.a2], LOWER_LEFT, "{case}");
    assert_eq!(rig.rt.backend.frames[&rig.b1], FULL_RIGHT, "{case}");
    assert_eq!(
        rig.rt.workspaces.engine(WorkspaceId::ONE).layout(),
        &layout,
        "{case}"
    );
}
