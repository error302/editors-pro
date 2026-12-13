import 'package:editors_pro/core/services/gallery_picker.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/widgets/transition_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  test('Gallery cancellation does not open another picker', () async {
    expect(
        await pickGallery(
            gallery: () async => [],
            documents: () async => fail('unexpected fallback')),
        isEmpty);
  });
  test('Gallery failure falls back to mixed media in selection order',
      () async {
    final files = [XFile('shot.mp4'), XFile('still.jpg')];
    expect(
        await pickGallery(
            gallery: () async =>
                throw PlatformException(code: 'no_available_camera'),
            documents: () async => files),
        files);
  });
  test('Only touching and unlocked video edges can take a transition', () {
    const a =
        ClipModel(id: 'a', assetId: 'video', startMs: 0, durationMs: 1000);
    const b =
        ClipModel(id: 'b', assetId: 'video', startMs: 1000, durationMs: 1000);
    const track = TrackModel(
        id: 'v', name: 'Video', trackType: TrackType.video, clips: [a, b]);
    expect(transitionEdges(track, a), (before: false, after: true, hint: null));
    expect(transitionEdges(track, b), (before: true, after: false, hint: null));
    for (final invalid in [
      track.copyWith(locked: true),
      track.copyWith(clips: [a]),
      track.copyWith(clips: [a, b.copyWith(startMs: 1001)]),
      track.copyWith(clips: [a, b.copyWith(locked: true)])
    ]) {
      expect(transitionEdges(invalid, a).hint, isNotNull);
      expect(transitionEdges(invalid, a).after, isFalse);
    }
  });
}
