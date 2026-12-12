use editors_pro_engine::audio::decoder::DecodedAudio;

#[test]
fn submillisecond_channel_rounding_never_swaps_stereo_or_leaves_partial_frames() {
    let samples: Vec<f32> = (0..1000).flat_map(|index| [index as f32, -(index as f32)]).collect();
    let buffer = DecodedAudio { samples, sample_rate: 44_100, channels: 2, duration_ms: 22 };
    let segment = buffer.segment(5, 10);
    assert_eq!(segment.samples.len() % 2, 0);
    assert_eq!(&segment.samples[..2], &[220.0, -220.0]);
    assert!(segment.samples.chunks_exact(2).all(|frame| frame[0] == -frame[1]));
    assert!(buffer.segment(10, 5).samples.is_empty());
    assert!(buffer.segment(30, 40).samples.is_empty());
    assert_eq!(DecodedAudio::silence(44_100, 2, 5).samples.len(), 440);
}

#[test]
fn still_image_is_silent_without_requesting_an_audio_decoder() {
    use editors_pro_engine::{api::EditorsProEngine, timeline::track::TrackType};

    let directory = tempfile::tempdir().unwrap();
    let photo = directory.path().join("photo.png");
    image::RgbaImage::from_pixel(4, 4, image::Rgba([80, 150, 50, 255]))
        .save(&photo)
        .unwrap();

    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Still audio test", None).unwrap();
    let track = engine.add_track(TrackType::Video, None).unwrap();
    let asset = engine.import_media(photo.to_str().unwrap()).unwrap();
    engine.add_clip(&track.id, &asset.id, 0, 1000).unwrap();

    let error = engine.get_audio_samples(&asset.id).err().unwrap();
    assert_eq!(error, "Still images have no audio stream");
    for start in [0, 100, 700] {
        let mixed = engine.mix_audio_at_time(start, 100).unwrap();
        assert_eq!(mixed.samples.len(), 8_820);
        assert!(mixed.samples.iter().all(|sample| *sample == 0.0));
    }
}

#[test]
fn clip_audio_gain_and_mute_affect_only_the_selected_interval() {
    use editors_pro_engine::{api::{EditorsProEngine, MediaAssetInfo}, timeline::track::TrackType};

    let fixture = tempfile::tempdir().unwrap();
    let source = fixture.path().join("audio.wav");
    std::fs::File::create(&source).unwrap();
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Per-clip audio", None).unwrap();
    let track = engine.add_track(TrackType::Audio, None).unwrap();
    engine.restore_media_asset(MediaAssetInfo {
        id: "audio".into(), file_path: source.to_str().unwrap().into(), file_name: "audio.wav".into(),
        media_type: "Audio".into(), duration_ms: Some(1000), width: None, height: None,
        file_size_bytes: 0, codec: None, bitrate: None,
    }).unwrap();
    let seed = |engine: &mut EditorsProEngine| {
        engine.set_audio_samples("audio", [0.4, -0.2].repeat(44100), 44100, 2);
    };
    seed(&mut engine);
    let first = engine.add_clip(&track.id, "audio", 0, 500).unwrap();
    engine.add_clip(&track.id, "audio", 500, 500).unwrap();
    let baseline = engine.mix_audio_at_time(0, 1000).unwrap();
    assert!(engine.set_clip_audio(&first.id, Some(f32::NAN), None).is_err());
    engine.set_clip_audio(&first.id, Some(0.5), None).unwrap();
    let gain = engine.mix_audio_at_time(0, 1000).unwrap();
    // 30 ms cut-edge fades zero the first samples at each clip start, so
    // assert the gained value after the fade (100 ms in) instead of [0].
    let gained = gain.samples_at_time(100, 100);
    assert!(gained.chunks_exact(2).all(|frame| frame == [0.2_f32.tanh(), (-0.1_f32).tanh()]));
    assert_eq!(gain.samples_at_time(500, 500), baseline.samples_at_time(500, 500));

    engine.set_clip_audio(&first.id, None, Some(true)).unwrap();
    let muted = engine.mix_audio_at_time(0, 1000).unwrap();
    assert!(muted.samples_at_time(0, 500).iter().all(|sample| *sample == 0.0));
    assert_eq!(muted.samples_at_time(500, 500), baseline.samples_at_time(500, 500));
    engine.undo().unwrap();
    assert_eq!(engine.mix_audio_at_time(0, 1000).unwrap().samples, gain.samples);
    engine.redo().unwrap();
    assert_eq!(engine.mix_audio_at_time(0, 1000).unwrap().samples, muted.samples);

    let project = fixture.path().join("audio.epp");
    engine.save_project(project.to_str().unwrap()).unwrap();
    engine.load_project(project.to_str().unwrap()).unwrap();
    seed(&mut engine);
    let first_after_reopen = engine.get_timeline_state().unwrap().tracks.into_iter()
        .flat_map(|track| track.clips).find(|clip| clip.id == first.id).unwrap();
    assert!(first_after_reopen.muted);
    assert_eq!(first_after_reopen.volume, 0.5);
    assert_eq!(engine.mix_audio_at_time(0, 1000).unwrap().samples, muted.samples);
}

#[test]
fn master_volume_scales_the_final_mix_once_and_persists_across_reopen() {
    use editors_pro_engine::{api::{EditorsProEngine, MediaAssetInfo}, timeline::track::TrackType};

    let fixture = tempfile::tempdir().unwrap();
    let source = fixture.path().join("audio.wav");
    std::fs::File::create(&source).unwrap();
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Master fader", None).unwrap();
    let track = engine.add_track(TrackType::Audio, None).unwrap();
    engine.restore_media_asset(MediaAssetInfo {
        id: "audio".into(), file_path: source.to_str().unwrap().into(), file_name: "audio.wav".into(),
        media_type: "Audio".into(), duration_ms: Some(1000), width: None, height: None,
        file_size_bytes: 0, codec: None, bitrate: None,
    }).unwrap();
    let seed = |engine: &mut EditorsProEngine| {
        engine.set_audio_samples("audio", [0.4, -0.2].repeat(44100), 44100, 2);
    };
    seed(&mut engine);
    engine.add_clip(&track.id, "audio", 0, 1000).unwrap();

    assert_eq!(engine.get_master_volume(), 1.0);
    let baseline = engine.mix_audio_at_time(0, 1000).unwrap();
    assert!(engine.set_master_volume(f32::NAN).is_err());

    engine.set_master_volume(0.5).unwrap();
    assert_eq!(engine.get_master_volume(), 0.5);
    assert_eq!(engine.get_project_info().unwrap().master_volume, 0.5);
    let halved = engine.mix_audio_at_time(0, 1000).unwrap();
    assert_eq!(halved.samples.len(), baseline.samples.len());
    assert!(
        halved.samples.iter().zip(&baseline.samples).all(|(sample, original)| *sample == original * 0.5),
        "master gain must scale the finished mix exactly once"
    );
    // Chunked mixes (the shape export uses) apply the same single gain.
    assert_eq!(
        engine.mix_audio_at_time(500, 500).unwrap().samples,
        halved.samples_at_time(500, 500)
    );

    // Out-of-range values clamp to the fader's 0.0–1.0 range.
    engine.set_master_volume(1.5).unwrap();
    assert_eq!(engine.get_master_volume(), 1.0);
    assert_eq!(engine.mix_audio_at_time(0, 1000).unwrap().samples, baseline.samples);

    engine.set_master_volume(0.5).unwrap();
    let project = fixture.path().join("master.epp");
    engine.save_project(project.to_str().unwrap()).unwrap();
    engine.load_project(project.to_str().unwrap()).unwrap();
    seed(&mut engine);
    assert_eq!(engine.get_master_volume(), 0.5);
    assert_eq!(engine.get_project_info().unwrap().master_volume, 0.5);
    assert_eq!(engine.mix_audio_at_time(0, 1000).unwrap().samples, halved.samples);
}

#[test]
fn legacy_project_settings_without_master_volume_default_to_full_gain() {
    use editors_pro_engine::project::ProjectSettings;

    let mut json = serde_json::to_value(ProjectSettings::default()).unwrap();
    json.as_object_mut().unwrap().remove("master_volume");
    let parsed: ProjectSettings = serde_json::from_value(json).unwrap();
    assert_eq!(parsed.master_volume, 1.0);
    assert_eq!(parsed.sanitized_master_volume(), 1.0);
}

#[test]
fn voiceover_ducks_background_across_chunks_and_survives_reopen() {
    use editors_pro_engine::{api::{EditorsProEngine, MediaAssetInfo}, timeline::track::TrackType};

    let temp = tempfile::tempdir().unwrap();
    let reload = temp.path().join("ducking.epp");
    let mut engine = EditorsProEngine::new();
    engine.initialize().unwrap();
    engine.create_project("Ducking test", None).unwrap();
    let music = engine.add_track(TrackType::Audio, Some("Music".into())).unwrap();
    let voice = engine.add_track(TrackType::Audio, Some("Voice".into())).unwrap();
    for (name, duration) in [("music", 1000), ("voice", 300)] {
        let file = temp.path().join(format!("{name}.wav"));
        std::fs::File::create(&file).unwrap();
        engine.restore_media_asset(MediaAssetInfo {
            id: name.into(),
            file_path: file.to_str().unwrap().into(),
            file_name: format!("{name}.wav"),
            media_type: "Audio".into(),
            duration_ms: Some(duration),
            width: None, height: None, file_size_bytes: 0, codec: None, bitrate: None,
        }).unwrap();
    }
    let seed = |engine: &mut EditorsProEngine| {
        engine.set_audio_samples("music", [0.4, 0.0].repeat(44100), 44100, 2);
        engine.set_audio_samples("voice", [0.0, 0.4].repeat(13230), 44100, 2);
    };
    seed(&mut engine);
    engine.add_clip(&music.id, "music", 0, 1000).unwrap();
    engine.add_clip(&voice.id, "voice", 300, 300).unwrap();
    let original = engine.mix_audio_at_time(0, 1000).unwrap();
    engine.set_ducking(voice.id.clone(), true, 0.25).unwrap();
    let ducked = engine.mix_audio_at_time(0, 1000).unwrap();
    let sample = |time: usize, channel: usize| ducked.samples[time * 44100 / 1000 * 2 + channel];
    assert!((sample(200, 0) - 0.4_f32.tanh()).abs() < 0.00001);
    assert!(sample(325, 0) < sample(300, 0) && sample(325, 0) > sample(400, 0));
    assert!((sample(400, 0) - 0.1_f32.tanh()).abs() < 0.00001);
    assert!((sample(400, 1) - 0.4_f32.tanh()).abs() < 0.00001);
    assert!(sample(750, 0) > sample(600, 0) && sample(750, 0) < sample(950, 0));
    assert!((sample(950, 0) - 0.4_f32.tanh()).abs() < 0.00001);
    for start in (0..1000).step_by(100) {
        assert_eq!(
            engine.mix_audio_at_time(start, 100).unwrap().samples,
            ducked.samples_at_time(start, 100),
        );
    }
    engine.save_project(reload.to_str().unwrap()).unwrap();
    engine.load_project(reload.to_str().unwrap()).unwrap();
    seed(&mut engine);
    assert_eq!(engine.mix_audio_at_time(0, 1000).unwrap().samples, ducked.samples);
    engine.toggle_track_visibility(&voice.id).unwrap();
    let muted = engine.mix_audio_at_time(0, 1000).unwrap();
    // Music alone at full level between the 30 ms cut-edge fades at the
    // clip's start/end (the first/last 30 ms ramp in/out by design).
    assert!(muted
        .samples_at_time(100, 800)
        .chunks_exact(2)
        .all(|frame| frame == [0.4_f32.tanh(), 0.0]));
    assert_ne!(original.samples, ducked.samples);
}

#[cfg(feature = "ffmpeg")]
mod codecs {
    use editors_pro_engine::audio::decoder::AudioDecoder;
    use editors_pro_engine::export_engine::encoder::{interleaved_f32_audio_frame, AudioEncoder};
    use std::path::Path;
    use ffmpeg_next as ff;

    fn stereo_tones(rate: u32, frames: usize) -> Vec<f32> {
        (0..frames).flat_map(|index| {
            let time = index as f32 / rate as f32;
            [(std::f32::consts::TAU * 440.0 * time).sin() * 0.45,
             (std::f32::consts::TAU * 880.0 * time).sin() * 0.18]
        }).collect()
    }

    fn write_wav(path: &Path, rate: u32, samples: &[f32]) {
        let data_size = samples.len() as u32 * 2;
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF"); wav.extend_from_slice(&(36 + data_size).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt "); wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes()); wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&rate.to_le_bytes()); wav.extend_from_slice(&(rate * 4).to_le_bytes());
        wav.extend_from_slice(&4u16.to_le_bytes()); wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data"); wav.extend_from_slice(&data_size.to_le_bytes());
        for sample in samples { wav.extend_from_slice(&((*sample * 32767.0) as i16).to_le_bytes()); }
        std::fs::write(path, wav).unwrap();
    }

    fn tone_magnitude(samples: &[f32], channel: usize, frequency: f64, rate: u32) -> f64 {
        let skip = (rate / 20) as usize; // Exclude codec startup/tail transients.
        let count = samples.len() / 2;
        let mut real = 0.0;
        let mut imaginary = 0.0;
        for index in skip..count.saturating_sub(skip) {
            let angle = std::f64::consts::TAU * frequency * index as f64 / rate as f64;
            real += samples[index * 2 + channel] as f64 * angle.cos();
            imaginary += samples[index * 2 + channel] as f64 * angle.sin();
        }
        real.hypot(imaginary) / count.max(1) as f64
    }

    fn assert_stereo_tones(samples: &[f32], rate: u32) {
        assert!(!samples.is_empty());
        assert!(samples.iter().all(|sample| sample.is_finite() && sample.abs() < 1.2));
        let left = tone_magnitude(samples, 0, 440.0, rate);
        let right = tone_magnitude(samples, 1, 880.0, rate);
        assert!(left > 0.08, "Left tone must remain audible: {left}");
        assert!(right > 0.025, "Right tone must remain audible: {right}");
        assert!(left > tone_magnitude(samples, 0, 880.0, rate) * 5.0, "Left must retain its distinct tone");
        assert!(right > tone_magnitude(samples, 1, 440.0, rate) * 5.0, "Right must retain its distinct tone");
    }

    #[test]
    fn planar_aac_frame_initializes_both_channels_and_tail_padding_exactly() {
        ff::init().unwrap();
        let frame = interleaved_f32_audio_frame(&[0.125, -0.25, 0.5, -0.75], 2, 4, 48_000, 123).unwrap();
        assert_eq!(frame.plane::<f32>(0), &[0.125, 0.5, 0.0, 0.0]);
        assert_eq!(frame.plane::<f32>(1), &[-0.25, -0.75, 0.0, 0.0]);
        assert_eq!(frame.pts(), Some(123));
        assert_eq!(frame.rate(), 48_000);
        for sample in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            assert!(interleaved_f32_audio_frame(&[sample, 0.0], 2, 1, 48_000, 0).is_err());
        }
        assert!(interleaved_f32_audio_frame(&[0.5], 2, 1, 48_000, 0).is_err());
        assert!(AudioEncoder::new(48_000, 3, 128).is_err());
    }

    #[test]
    fn stereo_wav_resampling_preserves_distinct_channels_and_exact_duration() {
        ff::init().unwrap();
        let directory = tempfile::tempdir().unwrap();
        let input = directory.path().join("stereo.wav");
        let original = stereo_tones(44_100, 16_537);
        write_wav(&input, 44_100, &original);
        let mut decoder = AudioDecoder::new(); decoder.open(input.to_str().unwrap()).unwrap();
        let decoded = decoder.decode_all(48_000, 2).unwrap();
        assert!((decoded.frame_count() as i64 - 18_000).abs() <= 2, "Resampling must exclude allocation padding and retain the tail: {}", decoded.frame_count());
        assert_stereo_tones(&decoded.samples, 48_000);
        assert!(decoder.decode_all(0, 2).is_err());
        assert!(decoder.decode_all(48_000, 0).is_err());
    }

    #[test]
    fn aac_roundtrip_preserves_finite_distinct_stereo_and_partial_final_frame() {
        ff::init().unwrap();
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("stereo.m4a");
        let mut output = ff::format::output(&path).unwrap();
        let mut encoder = AudioEncoder::new(48_000, 2, 192).unwrap();
        encoder.add_stream(&mut output).unwrap(); output.write_header().unwrap();
        let original = stereo_tones(48_000, 18_000);
        // Uneven chunks exercise buffering across channel and AAC boundaries.
        for chunk in original.chunks(777) { encoder.encode_samples(&mut output, chunk).unwrap(); }
        encoder.flush(&mut output).unwrap(); output.write_trailer().unwrap(); drop(output);
        let mut decoder = AudioDecoder::new(); decoder.open(path.to_str().unwrap()).unwrap();
        let decoded = decoder.decode_all(48_000, 2).unwrap();
        assert_stereo_tones(&decoded.samples, 48_000);
        assert!((decoded.frame_count() as i64 - 18_000).abs() <= 1024, "Only one final AAC frame may be padded: {}", decoded.frame_count());
    }

    #[cfg(target_os = "android")]
    #[test]
    fn voiceover_ducking_survives_aac_export() {
        use editors_pro_engine::{
            api::EditorsProEngine, export_engine::ExportSettings, project::ProjectSettings,
            timeline::track::TrackType,
        };

        let fixture = tempfile::tempdir().unwrap();
        let photo = fixture.path().join("photo.png");
        image::RgbaImage::from_pixel(8, 8, image::Rgba([70, 100, 110, 255]))
            .save(&photo).unwrap();
        let music = fixture.path().join("music.wav");
        let speech = fixture.path().join("voice.wav");
        let mut music_samples = stereo_tones(44_100, 44_100);
        for frame in music_samples.chunks_exact_mut(2) { frame[1] = 0.0; }
        let mut speech_samples = stereo_tones(44_100, 13_230);
        for frame in speech_samples.chunks_exact_mut(2) { frame[0] = 0.0; }
        write_wav(&music, 44_100, &music_samples);
        write_wav(&speech, 44_100, &speech_samples);

        let mut engine = EditorsProEngine::new();
        engine.initialize().unwrap();
        engine.create_project("Ducking export QA", Some(ProjectSettings {
            width: 320, height: 180, fps: 10.0, ..Default::default()
        })).unwrap();
        let video = engine.add_track(TrackType::Video, None).unwrap();
        let background = engine.add_track(TrackType::Audio, None).unwrap();
        let voice = engine.add_track(TrackType::Audio, None).unwrap();
        let mut add = |track: &str, path: &Path, start, duration| {
            let asset = engine.import_media(path.to_str().unwrap()).unwrap();
            engine.add_clip(track, &asset.id, start, duration).unwrap().id
        };
        add(&video.id, &photo, 0, 1000);
        let music_clip = add(&background.id, &music, 0, 1000);
        let voice_clip = add(&voice.id, &speech, 300, 300);
        engine.set_ducking(voice.id, true, 0.25).unwrap();

        let output = fixture.path().join("ducked.mp4");
        let mut settings = ExportSettings::hd_720p();
        settings.width = 320;
        settings.height = 180;
        settings.fps = 10.0;
        settings.audio_sample_rate = 48_000;
        let result = engine.export_video(output.to_str().unwrap(), settings.clone(), &|_| {}).unwrap();
        assert!(result.success);
        let mut decoder = AudioDecoder::new();
        decoder.open(output.to_str().unwrap()).unwrap();
        let decoded = decoder.decode_all(48_000, 2).unwrap();
        let tone = |audio: &editors_pro_engine::audio::decoder::DecodedAudio,
                    start_ms, end_ms, channel: usize, frequency: f64| {
            // These windows are already clear of codec startup, tail padding,
            // and the attack/release transitions.
            let segment = audio.segment(start_ms, end_ms);
            let mut cosine = 0.0;
            let mut sine = 0.0;
            let mut frames = 0;
            for (index, frame) in segment.samples.chunks_exact(2).enumerate() {
                let angle = std::f64::consts::TAU * frequency * index as f64 / 48_000.0;
                cosine += f64::from(frame[channel]) * angle.cos();
                sine += f64::from(frame[channel]) * angle.sin();
                frames += 1;
            }
            assert!(frames > 0);
            2.0 * cosine.hypot(sine) / f64::from(frames)
        };
        let before = tone(&decoded, 120, 220, 0, 440.0);
        let during = tone(&decoded, 440, 540, 0, 440.0);
        let after = tone(&decoded, 920, 980, 0, 440.0);
        println!("Music amplitude before={before:.4}, under voice={during:.4}, after={after:.4}");
        assert!(before > 0.15);
        assert!((0.18..0.35).contains(&(during / before)), "{during} / {before}");
        assert!((0.8..1.2).contains(&(after / before)), "{after} / {before}");
        assert!(tone(&decoded, 440, 540, 1, 880.0) > 0.06);
        assert!(tone(&decoded, 120, 220, 1, 880.0) < 0.015);

        engine.set_clip_audio(&music_clip, Some(0.5), None).unwrap();
        engine.set_clip_audio(&voice_clip, None, Some(true)).unwrap();
        let output = fixture.path().join("clip-controls.mp4");
        assert!(engine.export_video(output.to_str().unwrap(), settings, &|_| {}).unwrap().success);
        decoder.open(output.to_str().unwrap()).unwrap();
        let mixed = decoder.decode_all(48_000, 2).unwrap();
        let music_before = tone(&mixed, 120, 220, 0, 440.0);
        let music_during_mute = tone(&mixed, 440, 540, 0, 440.0);
        let muted_voice = tone(&mixed, 440, 540, 1, 880.0);
        println!("Clip-gain ratio={:.3}, gain while voice muted={music_during_mute:.4}, muted voice={muted_voice:.5}", music_before / before);
        assert!((0.45..0.57).contains(&(music_before / before)));
        assert!((0.9..1.1).contains(&(music_during_mute / music_before)));
        assert!(muted_voice < 0.01);
    }

    #[cfg(target_os = "android")]
    #[test]
    fn edited_photo_song_text_export_and_saved_playable_preview_roundtrip() {
        use editors_pro_engine::{api::{EditorsProEngine, project_preview}, project::ProjectSettings,
            timeline::track::TrackType, export_engine::ExportSettings};
        let directory = tempfile::tempdir().unwrap().keep();
        let photo = directory.join("photo.png");
        image::RgbaImage::from_pixel(320, 180, image::Rgba([80, 150, 50, 255])).save(&photo).unwrap();
        let song = directory.join("song.wav");
        write_wav(&song, 44_100, &stereo_tones(44_100, 44_100));
        let mut engine = EditorsProEngine::new(); engine.initialize().unwrap();
        engine.create_project("Android media workflow QA", Some(ProjectSettings {
            width: 320, height: 180, fps: 12.0, ..Default::default()
        })).unwrap();
        let video = engine.add_track(TrackType::Video, Some("Photo".into())).unwrap();
        let audio = engine.add_track(TrackType::Audio, Some("Song".into())).unwrap();
        let text = engine.add_track(TrackType::Text, Some("Title".into())).unwrap();
        let image_asset = engine.import_media(photo.to_str().unwrap()).unwrap();
        let song_asset = engine.import_media(song.to_str().unwrap()).unwrap();
        assert_eq!(song_asset.media_type, "Audio");
        let clip = engine.add_clip(&video.id, &image_asset.id, 0, 1000).unwrap();
        engine.add_clip(&audio.id, &song_asset.id, 0, 1000).unwrap();
        engine.set_filter_look(&clip.id, "noir", 1.0, true).unwrap();
        engine.add_text_clip(&text.id, "Editors Pro", "Inter-Bold", 26.0, "#FF0000", 0.5, 0.5, 0, 1000).unwrap();
        let expected = engine.get_frame(500).unwrap();
        assert!(expected.data.chunks_exact(4).filter(|p| p[0] > 150 && p[0] > p[1].saturating_add(50)).count() > 60);
        let project = directory.join("edited.epp");
        engine.save_project(project.to_str().unwrap()).unwrap(); engine.load_project(project.to_str().unwrap()).unwrap();
        assert_eq!(engine.get_frame(500).unwrap().data, expected.data);
        let output = directory.join("export.mp4");
        let mut settings = ExportSettings::hd_720p(); settings.width=320; settings.height=180;
        settings.fps=12.0; settings.audio_sample_rate=48_000; settings.bitrate_kbps=900;
        assert!(engine.export_video(output.to_str().unwrap(), settings, &|_| {}).unwrap().success);
        let input = ff::format::input(&output).unwrap();
        assert!(input.streams().best(ff::media::Type::Video).is_some());
        assert!(input.streams().best(ff::media::Type::Audio).is_some()); drop(input);
        let mut decoder = AudioDecoder::new(); decoder.open(output.to_str().unwrap()).unwrap();
        assert_stereo_tones(&decoder.decode_all(48_000, 2).unwrap().samples, 48_000);
        let exported = engine.import_media(output.to_str().unwrap()).unwrap();
        assert_eq!((exported.width, exported.height), (Some(320), Some(180)));
        let cover = directory.join("cover.png"); let preview = directory.join("preview.mp4");
        let job = project_preview::start_job(project_preview::PreviewRequest {
            project_path: project.to_str().unwrap().into(), cover_path: cover.to_str().unwrap().into(),
            video_path: Some(preview.to_str().unwrap().into())
        }).unwrap();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(90);
        loop {
            let status = project_preview::job_status(&job.job_id).unwrap();
            if status.finished {
                assert!(status.error.is_none(), "{:?}", status.error);
                assert!(status.cover_ready && status.video_ready); break;
            }
            assert!(std::time::Instant::now() < deadline, "Preview timed out");
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        project_preview::release_job(&job.job_id).unwrap();
        assert_eq!(image::open(&cover).unwrap().to_rgba8().as_raw(), &expected.data);
        decoder.open(preview.to_str().unwrap()).unwrap();
        assert_stereo_tones(&decoder.decode_all(48_000, 2).unwrap().samples, 48_000);
        println!("ANDROID_MEDIA_WORKFLOW_OUTPUT={}", directory.display());
    }
}
