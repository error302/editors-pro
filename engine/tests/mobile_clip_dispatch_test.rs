use std::ffi::{CStr, CString};

use editors_pro_engine::api::ffi_dispatch::{editors_pro_dispatch, editors_pro_free_string};
use image::{GenericImageView, Rgba, RgbaImage};
use serde_json::{json, Value};

fn envelope(method: &str, args: Value) -> Value {
    let name = CString::new(method).unwrap();
    let args = CString::new(args.to_string()).unwrap();
    unsafe {
        let result = editors_pro_dispatch(name.as_ptr(), args.as_ptr());
        let response = serde_json::from_slice(CStr::from_ptr(result).to_bytes());
        editors_pro_free_string(result);
        response.unwrap()
    }
}

fn dispatch(method: &str, args: Value) -> Value {
    let response = envelope(method, args);
    assert_eq!(response["ok"], true, "{method}: {response}");
    response["data"].clone()
}

fn clips_on<'a>(state: &'a Value, track_id: &Value) -> &'a Value {
    &state["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|track| &track["id"] == track_id)
        .unwrap()["clips"]
}

#[test]
fn mobile_clip_tools_commit_native_edits_through_the_dart_dispatch_contract() {
    let dir = tempfile::tempdir().unwrap();
    dispatch("initialize", json!({}));
    let project = dispatch(
        "create_project",
        json!({"name": "Mobile cuts", "settings": {
            "width": 64, "height": 64, "fps": 30.0,
        }}),
    );
    let track = dispatch(
        "add_track",
        json!({"track_type": "Video", "name": "Picture"}),
    );
    let add = |name: &str, color: [u8; 4], start| {
        let source = dir.path().join(name);
        RgbaImage::from_pixel(16, 16, Rgba(color))
            .save(&source)
            .unwrap();
        let asset = dispatch("import_media", json!({"file_path": source}));
        dispatch(
            "add_clip",
            json!({"track_id": track["id"], "asset_id": asset["id"],
            "start_ms": start, "duration_ms": 2_000}),
        )
    };
    let left = add("left.png", [230, 0, 0, 255], 0);
    let right = add("right.png", [0, 0, 230, 255], 2_000);
    let original_sources = dispatch("get_timeline_state", json!({}));
    let replace = json!({"clip_id": left["id"], "asset_id": right["asset_id"]});
    assert_eq!(envelope("replace_clip_source", json!({
        "clip_id": left["id"], "asset_id": "unknown"
    }))["ok"], false);
    assert_eq!(dispatch("get_timeline_state", json!({})), original_sources);
    dispatch("replace_clip_source", replace);
    let changed_sources = dispatch("get_timeline_state", json!({}));
    let changed_clip = &clips_on(&changed_sources, &track["id"])[0];
    assert_eq!(changed_clip["id"], left["id"]);
    assert_eq!(changed_clip["asset_id"], right["asset_id"]);
    assert_eq!(changed_clip["duration_ms"], left["duration_ms"]);
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), original_sources);
    dispatch("redo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), changed_sources);
    dispatch("undo", json!({}));

    let mut transition = json!({
        "clip_id": left["id"], "transition_type": "Slide Left",
        "duration_ms": "500", "direction": "out", "easing": "ease_out",
    });
    assert_eq!(dispatch("add_transition", transition.clone())["easing"], "ease_out");
    transition["easing"] = json!("unknown");
    assert_eq!(envelope("add_transition", transition)["ok"], false);
    assert_eq!(
        dispatch("get_clip_transition", json!({"clip_id": right["id"], "direction": "in"}))["easing"],
        "ease_out"
    );
    let split = json!({
        "project_id": project["id"], "track_id": track["id"], "clip_id": left["id"],
        "asset_id": left["asset_id"], "start_ms": 0, "duration_ms": 2000,
        "trim_start_ms": 0, "trim_end_ms": 0, "speed": 1.0, "times_ms": [600, 1200]
    });
    let before = dispatch("get_timeline_state", json!({}));
    let mut bad_cut = split.clone();
    bad_cut["times_ms"] = json!([600, 2000]);
    assert_eq!(envelope("split_clip_batch", bad_cut)["ok"], false);
    let mut stale = split.clone();
    stale["duration_ms"] = json!(1999);
    assert_eq!(envelope("split_clip_batch", stale)["ok"], false);
    assert_eq!(dispatch("get_timeline_state", json!({})), before);
    let pieces = dispatch("split_clip_batch", split.clone());
    assert_eq!(pieces.as_array().unwrap().len(), 3);
    assert_eq!(pieces[1]["start_ms"], 600);
    assert_eq!(pieces[2]["start_ms"], 1200);
    let incoming = dispatch("get_clip_transition", json!({"clip_id": right["id"], "direction": "in"}));
    assert_eq!(incoming["from_clip_id"], pieces[2]["id"]);
    let after = dispatch("get_timeline_state", json!({}));
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), before);
    dispatch("redo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), after);
    dispatch("undo", json!({}));
    let range = json!({"clip": split.clone(), "keep_start_ms": 200, "keep_end_ms": 1800});
    let mut invalid = range.clone();
    invalid["clip"]["times_ms"] = json!([600, 1800]);
    assert_eq!(envelope("edit_clip_range", invalid)["ok"], false);
    assert_eq!(dispatch("get_timeline_state", json!({})), before);
    let kept = dispatch("edit_clip_range", range);
    assert_eq!(kept.as_array().unwrap().len(), 3);
    assert_eq!(kept[0]["start_ms"], 200);
    assert_eq!(kept[0]["trim_start_ms"], 200);
    assert_eq!(kept[2]["start_ms"], 1200);
    assert_eq!(kept[2]["duration_ms"], 600);
    assert_eq!(kept[2]["trim_end_ms"], 200);
    assert!(dispatch("get_clip_transition", json!({"clip_id": right["id"], "direction": "in"})).is_null());
    let after_range = dispatch("get_timeline_state", json!({}));
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), before);
    dispatch("redo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), after_range);
    dispatch("undo", json!({}));
    dispatch("remove_transition", json!({"clip_id": right["id"], "direction": "in"}));
    let edit = |id: &Value, operation, time: Option<&str>| {
        dispatch(
            "edit_clip",
            json!({"clip_id": id, "operation": operation, "time_ms": time}),
        )
    };
    let left_id = &left["id"];
    let rejected_slip = envelope(
        "slip_clip",
        json!({"clip_id": left_id, "source_start_ms": 100}),
    );
    assert_eq!(rejected_slip["ok"], false);
    assert_eq!(rejected_slip["error"], "Source slip requires timed media");
    let start = edit(left_id, "trim_in", Some("300"));
    assert_eq!(start["id"], *left_id);
    assert_eq!(start["start_ms"], 300);
    assert_eq!(start["trim_start_ms"], 300);
    let end = edit(left_id, "trim_out", Some("1500"));
    assert_eq!(end["duration_ms"], 1200);
    assert_eq!(dispatch("get_timeline_duration", json!({})), 4_000);
    dispatch("undo", json!({}));
    let ripple = edit(left_id, "ripple_trim_out", Some("1500"));
    assert_eq!(ripple["duration_ms"], 1_200);
    assert_eq!(dispatch("get_timeline_duration", json!({})), 3_500);
    let duplicate = edit(left_id, "duplicate", None);
    assert_ne!(duplicate["id"], *left_id);
    assert_eq!(duplicate["start_ms"], 1_500);
    assert!(edit(&duplicate["id"], "ripple_delete", None).is_null());
    let preserved = dispatch("get_timeline_state", json!({}));
    let clips = clips_on(&preserved, &track["id"]);
    assert_eq!(clips[1]["id"], right["id"]);
    assert_eq!(clips[1]["start_ms"], 1_500);
    assert_eq!(
        envelope(
            "edit_clip",
            json!({"clip_id": left_id, "operation": "trim_out"})
        )["ok"],
        false
    );
    assert_eq!(dispatch("get_timeline_state", json!({})), preserved);

    let recipe = json!({"version": 1, "effects": [
        {"name": "Grayscale", "enabled": true, "parameters": {}},
    ]});
    dispatch(
        "apply_effect_recipe",
        json!({"clip_id": left_id, "recipe_json": recipe.to_string()}),
    );
    let frame = dispatch("get_frame", json!({"time_ms": "500"}));
    let bytes: Vec<u8> = serde_json::from_value(frame).unwrap();
    let image = image::load_from_memory(&bytes).unwrap();
    let [r, g, b, a] = image.get_pixel(image.width() / 2, image.height() / 2).0;
    assert!(r > 0 && r == g && g == b && a == 255, "{:?}", [r, g, b, a]);
    let path = dir.path().join("mobile.epp");
    assert_eq!(
        dispatch(
            "save_project",
            json!({"path": path, "include_duration": true})
        ),
        3_500
    );
    dispatch("load_project", json!({"path": path}));
    let saved = dispatch("get_timeline_state", json!({}));
    assert_eq!(
        clips_on(&saved, &track["id"])[0]["effects"][0]["name"],
        "Grayscale"
    );
    assert_eq!(saved["duration_ms"], 3_500);

    let outgoing = add("roll-red.png", [230, 0, 0, 255], 5_000);
    let incoming = add("roll-blue.png", [0, 0, 230, 255], 6_500);
    dispatch("trim_clip", json!({"clip_id": outgoing["id"], "trim_start_ms": 0, "trim_end_ms": 500}));
    dispatch("trim_clip", json!({"clip_id": incoming["id"], "trim_start_ms": 500, "trim_end_ms": 0}));
    let before_roll = dispatch("get_timeline_state", json!({}));
    dispatch("roll_cut", json!({"left_id": outgoing["id"], "right_id": incoming["id"],
        "expected_cut_ms": 6500, "new_cut_ms": 6750}));
    let rolled = dispatch("get_timeline_state", json!({}));
    let clips = clips_on(&rolled, &track["id"]).as_array().unwrap();
    assert_eq!(clips.iter().find(|clip| clip["id"] == outgoing["id"]).unwrap()["duration_ms"], 1750);
    assert_eq!(clips.iter().find(|clip| clip["id"] == incoming["id"]).unwrap()["start_ms"], 6750);
    assert_eq!(rolled["duration_ms"], before_roll["duration_ms"]);
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), before_roll);
    dispatch("redo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), rolled);

    let left = add("slide-left.png", [230, 40, 0, 255], 9000);
    let middle = add("slide-middle.png", [20, 230, 0, 255], 10500);
    let right = add("slide-right.png", [0, 20, 230, 255], 12500);
    dispatch("trim_clip", json!({"clip_id": left["id"], "trim_start_ms": 0, "trim_end_ms": 500}));
    dispatch("trim_clip", json!({"clip_id": right["id"], "trim_start_ms": 500, "trim_end_ms": 0}));
    let before_slide = dispatch("get_timeline_state", json!({}));
    dispatch("slide_clip", json!({"left_id": left["id"], "clip_id": middle["id"],
        "right_id": right["id"], "expected_start_ms": 10500, "expected_duration_ms": 2000,
        "new_start_ms": 10750}));
    let slid = dispatch("get_timeline_state", json!({}));
    let clips = clips_on(&slid, &track["id"]).as_array().unwrap();
    assert_eq!(clips.iter().find(|clip| clip["id"] == left["id"]).unwrap()["duration_ms"], 1750);
    assert_eq!(clips.iter().find(|clip| clip["id"] == middle["id"]).unwrap()["start_ms"], 10750);
    assert_eq!(clips.iter().find(|clip| clip["id"] == right["id"]).unwrap()["start_ms"], 12750);
    assert_eq!(slid["duration_ms"], before_slide["duration_ms"]);
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), before_slide);
    dispatch("redo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), slid);

    assert_eq!(envelope("add_overlay", json!({
        "asset_id": middle["asset_id"], "start_ms": -1
    }))["ok"], false);
    assert_eq!(dispatch("get_timeline_state", json!({})), slid);
    let overlay = dispatch("add_overlay", json!({
        "asset_id": middle["asset_id"], "start_ms": 11000
    }));
    let with_overlay = dispatch("get_timeline_state", json!({}));
    assert_eq!(overlay["start_ms"], 11000);
    assert_eq!(with_overlay["tracks"][0]["id"], overlay["track_id"]);
    assert_eq!(with_overlay["tracks"][0]["is_overlay"], true);
    assert_eq!(with_overlay["tracks"][0]["clips"][0]["id"], overlay["id"]);
    let layout_args = json!({"clip_id": overlay["id"], "time_ms": 11200});
    assert_eq!(dispatch("get_overlay_layout", layout_args.clone())["position_x"], 0.25);
    dispatch("set_overlay_layout", json!({
        "clip_id": overlay["id"], "time_ms": 11200, "property": "rotation", "value": 90
    }));
    assert_eq!(dispatch("get_overlay_layout", layout_args.clone())["rotation"], 90.0);
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_overlay_layout", layout_args)["rotation"], 0.0);
    dispatch("undo", json!({}));
    assert_eq!(dispatch("get_timeline_state", json!({})), slid);
}
