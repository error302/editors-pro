import 'package:editors_pro/src/rust/api/effect_thumbnails.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EffectThumbnailService', () {
    test('reports no artwork when the native engine is unavailable', () async {
      final service = EffectThumbnailService();
      final look = await service.thumbnail(
        clipId: 'clip-1',
        kind: EffectThumbnailKind.look,
        gradeId: 'warm',
        timeMs: 1200,
      );
      final effect = await service.thumbnail(
        clipId: 'clip-1',
        kind: EffectThumbnailKind.effect,
        gradeId: 'Brightness',
        timeMs: 1200,
      );

      // A missing render must stay missing: the tile then shows the ungraded
      // clip frame instead of a stand-in grade.
      expect(look, isNull);
      expect(effect, isNull);
    });

    test('ignores an empty clip or grade instead of rendering', () async {
      final service = EffectThumbnailService();
      expect(
        await service.thumbnail(
          clipId: '',
          kind: EffectThumbnailKind.look,
          gradeId: 'warm',
          timeMs: 0,
        ),
        isNull,
      );
      expect(
        await service.thumbnail(
          clipId: 'clip-1',
          kind: EffectThumbnailKind.look,
          gradeId: '',
          timeMs: 0,
        ),
        isNull,
      );
    });
  });
}
