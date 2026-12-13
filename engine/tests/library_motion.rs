use editors_pro_engine::effects::{
    filters::FilterType,
    transitions::{Transition, TransitionType},
};

#[test]
fn all_motion_types_roundtrip_and_have_clean_endpoints() {
    let a: Vec<u8> = (0..99).flat_map(|i| [i, 2, 10, 255]).collect();
    let b: Vec<u8> = (0..99).flat_map(|i| [90, i, 60, 255]).collect();
    let mut count = 0;
    for kind in TransitionType::all_transitions()
        .into_iter()
        .filter(|k| k.uses_frame_transform())
    {
        count += 1;
        assert_eq!(
            TransitionType::from_str_lossy(kind.display_name()),
            Some(kind)
        );
        let tr = Transition::new(kind, 500, "a", "b");
        let render = |t| tr.blend_frames(&a, &b, 11, 9, t);
        assert_eq!(render(0.0), a);
        assert_eq!(render(1.0), b);
        assert_ne!(render(0.5), a);
        assert_ne!(render(0.5), b);
    }
    assert_eq!(count, 15);
}

#[test]
fn library_strength_is_bounded_and_changes_neutral_filters() {
    for kind in FilterType::all_filters() {
        for amount in [0.1, 0.65, 1.0] {
            for p in kind.library_effect(amount).parameters {
                assert!((p.min_value..=p.max_value).contains(&p.value), "{}", p.name);
            }
        }
    }
    assert_eq!(
        FilterType::Hue.library_effect(0.5).parameters[0].value,
        60.0
    );
}
