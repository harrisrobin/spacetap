use std::collections::HashMap;

use crate::{
    Axis, BindingState, Direction, PhysicalWindowId, Rect, Slot, SlotId, config::LayoutMode,
};

use super::{Child, LayoutTree, Node};

fn slot(id: u64) -> Slot {
    Slot {
        id: SlotId(id),
        binding: BindingState::Bound(PhysicalWindowId {
            app: crate::AppInstanceId {
                pid: id as i32,
                launched_at: 1,
            },
            window_id: id as u32,
        }),
    }
}

fn five_app_ultrawide_tree() -> (LayoutTree, HashMap<SlotId, &'static str>, Rect) {
    let output = Rect {
        x: 0,
        y: 0,
        width: 5120,
        height: 1440,
    };
    let bundles = HashMap::from([
        (SlotId(1), "com.example.Aside"),
        (SlotId(2), "com.example.Slack"),
        (SlotId(3), "com.example.Zed"),
        (SlotId(4), "com.example.Rex"),
        (SlotId(5), "com.example.Zen"),
    ]);
    let tree = LayoutTree {
        root: Node::Split {
            axis: Axis::Horizontal,
            auto_axis: false,
            children: vec![
                Child {
                    weight: 1024,
                    node: Node::Split {
                        axis: Axis::Vertical,
                        auto_axis: false,
                        children: vec![
                            Child {
                                weight: 576,
                                node: Node::Leaf(SlotId(1)),
                            },
                            Child {
                                weight: 864,
                                node: Node::Leaf(SlotId(2)),
                            },
                        ],
                    },
                },
                Child {
                    weight: 1536,
                    node: Node::Leaf(SlotId(3)),
                },
                Child {
                    weight: 1280,
                    node: Node::Leaf(SlotId(4)),
                },
                Child {
                    weight: 1280,
                    node: Node::Leaf(SlotId(5)),
                },
            ],
        },
    };
    (tree, bundles, output)
}

#[test]
fn each_departing_tile_in_a_five_app_nested_layout_returns_to_its_exact_frame() {
    let (original, bundles, output) = five_app_ultrawide_tree();
    let expected: HashMap<SlotId, Rect> = original.placements(output).into_iter().collect();

    for departed in [SlotId(1), SlotId(2), SlotId(3), SlotId(4), SlotId(5)] {
        let remembered = original
            .remember_tile(departed, &bundles)
            .expect("remembered");
        let mut tree = original.clone();
        let remaining_slots: Vec<Slot> = [1, 2, 3, 4, 5]
            .into_iter()
            .filter(|&id| SlotId(id) != departed)
            .map(slot)
            .collect();
        assert!(tree.sync_near(
            Axis::Horizontal,
            &remaining_slots,
            Some(remaining_slots[0].id),
            LayoutMode::Dwindle,
            output,
        ));

        let live_bundles: HashMap<SlotId, &str> = remaining_slots
            .iter()
            .map(|s| (s.id, bundles[&s.id]))
            .collect();
        assert!(
            tree.insert_remembered(departed, &remembered, &live_bundles),
            "departed={departed:?}"
        );
        let all_slots: Vec<Slot> = (1..=5).map(slot).collect();
        tree.validate(&all_slots).unwrap();

        let restored: HashMap<SlotId, Rect> = tree.placements(output).into_iter().collect();
        for (&id, &want) in &expected {
            let got = restored[&id];
            assert!(
                got.approximately_equals(want, 1),
                "departed={departed:?} slot={id:?} got={got:?} want={want:?}"
            );
        }
    }
}

#[test]
fn rebuilding_a_five_app_nested_layout_from_empty_converges_under_scrambled_orders() {
    let (original, bundles, output) = five_app_ultrawide_tree();
    let expected: HashMap<SlotId, Rect> = original.placements(output).into_iter().collect();
    let tiles: HashMap<SlotId, _> = (1..=5)
        .map(|id| {
            let s = SlotId(id);
            (s, original.remember_tile(s, &bundles).unwrap())
        })
        .collect();

    let orders = [
        [1, 2, 3, 4, 5],
        [5, 4, 3, 2, 1],
        [5, 2, 4, 1, 3],
        [1, 2, 5, 3, 4],
        [5, 1, 2, 4, 3],
        [3, 5, 1, 4, 2],
    ];
    for order in orders {
        let mut tree = LayoutTree::default();
        let mut present: Vec<Slot> = Vec::new();
        for id in order {
            let s = slot(id);
            present.push(s.clone());
            let recalled = HashMap::from([(s.id, &tiles[&s.id])]);
            let live_bundles: HashMap<SlotId, &str> =
                present.iter().map(|p| (p.id, bundles[&p.id])).collect();
            assert!(tree.sync_shown_with_recalled(
                Axis::Horizontal,
                &present,
                present.first().map(|p| p.id),
                LayoutMode::Dwindle,
                output,
                None,
                &recalled,
                &live_bundles,
            ));
            tree.validate(&present).unwrap();
        }
        let restored: HashMap<SlotId, Rect> = tree.placements(output).into_iter().collect();
        for (&id, &want) in &expected {
            let got = restored[&id];
            assert!(
                got.approximately_equals(want, 1),
                "order={order:?} slot={id:?} got={got:?} want={want:?}"
            );
        }
    }
}

#[test]
fn nested_binary_dwindle_tree_preserves_inner_split_and_weights_on_relaunch() {
    let output = Rect {
        x: 0,
        y: 0,
        width: 2560,
        height: 1440,
    };
    let bundles = HashMap::from([
        (SlotId(1), "com.example.Left"),
        (SlotId(2), "com.example.Mid"),
        (SlotId(3), "com.example.Right"),
    ]);
    // Split(H, [Left(50%), Split(H, [Mid(60% of right = 30%), Right(40% of right = 20%)])])
    let original = LayoutTree {
        root: Node::Split {
            axis: Axis::Horizontal,
            auto_axis: true,
            children: vec![
                Child {
                    weight: 1280,
                    node: Node::Leaf(SlotId(1)),
                },
                Child {
                    weight: 1280,
                    node: Node::Split {
                        axis: Axis::Horizontal,
                        auto_axis: true,
                        children: vec![
                            Child {
                                weight: 768,
                                node: Node::Leaf(SlotId(2)),
                            },
                            Child {
                                weight: 512,
                                node: Node::Leaf(SlotId(3)),
                            },
                        ],
                    },
                },
            ],
        },
    };
    let expected: HashMap<SlotId, Rect> = original.placements(output).into_iter().collect();
    let mid_tile = original.remember_tile(SlotId(2), &bundles).unwrap();

    let mut tree = original.clone();
    let remaining = vec![slot(1), slot(3)];
    tree.sync_near(
        Axis::Horizontal,
        &remaining,
        Some(SlotId(1)),
        LayoutMode::Dwindle,
        output,
    );
    let live_bundles = HashMap::from([
        (SlotId(1), "com.example.Left"),
        (SlotId(3), "com.example.Right"),
    ]);
    assert!(tree.insert_remembered(SlotId(2), &mid_tile, &live_bundles));
    tree.validate(&[slot(1), slot(2), slot(3)]).unwrap();

    let restored: HashMap<SlotId, Rect> = tree.placements(output).into_iter().collect();
    for (&id, &want) in &expected {
        assert!(restored[&id].approximately_equals(want, 1));
    }
}

#[test]
fn missing_neighbors_fall_back_so_caller_splits_the_focused_tile() {
    let (original, bundles, _) = five_app_ultrawide_tree();
    let rex_tile = original.remember_tile(SlotId(4), &bundles).unwrap();

    let mut unrelated = LayoutTree::flat(Axis::Horizontal, [SlotId(10), SlotId(11)]);
    assert!(unrelated.move_relative(SlotId(11), SlotId(10), Direction::Right));
    let unrelated_bundles = HashMap::from([
        (SlotId(10), "com.example.Browser"),
        (SlotId(11), "com.example.Mail"),
    ]);
    assert!(!unrelated.insert_remembered(SlotId(4), &rex_tile, &unrelated_bundles));
}
