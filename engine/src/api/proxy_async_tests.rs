use super::*;
use crate::proxy::ProxyMetadata;

fn metadata(asset_id: &str, original_path: &str, proxy_path: &str) -> ProxyMetadata {
    ProxyMetadata {
        original_asset_id: asset_id.to_string(),
        original_path: original_path.to_string(),
        proxy_path: proxy_path.to_string(),
        quality: ProxyQuality::P480,
        original_width: 3840,
        original_height: 2160,
        proxy_width: 854,
        proxy_height: 480,
        generated_at: 1,
        file_size_bytes: 1,
    }
}

fn engine_with_asset(source_path: &str) -> EditorsProEngine {
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("proxy test", None).unwrap();
    let mut asset = MediaAsset::new(source_path, MediaType::Video);
    asset.width = Some(3840);
    asset.height = Some(2160);
    engine.project.as_mut().unwrap().add_media_asset(asset);
    engine
}

#[test]
fn completed_proxy_is_adopted_only_for_preview() {
    let temp = tempfile::tempdir().unwrap();
    let proxy = temp.path().join("ready.mp4");
    std::fs::write(&proxy, [1]).unwrap();
    let mut engine = engine_with_asset("/library/original.mp4");

    engine.proxy_result_sender.send(ProxyJobResult {
        asset_id: engine.project.as_ref().unwrap().media_assets[0].id.clone(),
        result: Ok(metadata(
            &engine.project.as_ref().unwrap().media_assets[0].id,
            "/library/original.mp4",
            proxy.to_str().unwrap(),
        )),
    }).unwrap();
    engine.collect_finished_proxies();

    let asset = &engine.project.as_ref().unwrap().media_assets[0];
    assert_eq!(engine.resolve_asset_path(asset, true), proxy.to_string_lossy());
    assert_eq!(engine.resolve_asset_path(asset, false), "/library/original.mp4");
}

#[test]
fn stale_proxy_result_cannot_replace_another_source() {
    let temp = tempfile::tempdir().unwrap();
    let proxy = temp.path().join("stale.mp4");
    std::fs::write(&proxy, [1]).unwrap();
    let mut engine = engine_with_asset("/library/new-source.mp4");
    let asset_id = engine.project.as_ref().unwrap().media_assets[0].id.clone();

    engine.proxy_result_sender.send(ProxyJobResult {
        asset_id: asset_id.clone(),
        result: Ok(metadata(&asset_id, "/library/old-source.mp4", proxy.to_str().unwrap())),
    }).unwrap();
    engine.collect_finished_proxies();

    assert!(engine.get_proxy_path(&asset_id).is_none());
}

#[test]
fn failed_worker_is_removed_from_pending_queue() {
    let mut engine = EditorsProEngine::new();
    engine.queue_proxy_generation("missing", "/definitely/not/a/video.mp4");
    assert!(engine.pending_proxy_assets.contains("missing"));

    for _ in 0..100 {
        engine.collect_finished_proxies();
        if !engine.pending_proxy_assets.contains("missing") {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    assert!(!engine.pending_proxy_assets.contains("missing"));
}

#[test]
fn completed_proxy_is_reused_after_project_reopen() {
    let temp = tempfile::tempdir().unwrap();
    let cache = temp.path().join("cache");
    let proxy_dir = cache.join("proxies");
    std::fs::create_dir_all(&proxy_dir).unwrap();
    let mut engine = engine_with_asset("/library/original.mp4");
    let asset_id = engine.project.as_ref().unwrap().media_assets[0].id.clone();
    std::fs::write(proxy_dir.join(format!("{asset_id}_proxy.mp4")), [1, 2, 3]).unwrap();
    engine.set_cache_dir(cache.to_str().unwrap());

    engine.restore_cached_proxies();

    let asset = &engine.project.as_ref().unwrap().media_assets[0];
    assert!(engine.resolve_asset_path(asset, true).ends_with("_proxy.mp4"));
    assert_eq!(engine.resolve_asset_path(asset, false), "/library/original.mp4");
}
