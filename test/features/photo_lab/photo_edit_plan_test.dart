import 'package:editors_pro/features/photo_lab/data/photo_edit_plan.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('typed proposal applies only to the four photo adjustments', () {
    const base = PhotoRecipe(quarterTurns: 1, saturation: -0.4);
    final plan = PhotoEditPlan.fromProvider(
      '{"changes":[{"control":"exposure","value":1.25},{"control":"warmth","value":0.3}]}',
    );
    final candidate = plan.apply(base);
    expect(candidate.exposure, 1.25);
    expect(candidate.warmth, 0.3);
    expect(candidate.quarterTurns, 1);
    expect(candidate.saturation, -0.4);
    expect(base.exposure, 0);
  });

  test('rejects commands, unknown fields, duplicate controls, and bad bounds',
      () {
    for (final payload in [
      '{"changes":[{"control":"run","value":1}]}',
      '{"path":"photo.jpg","changes":[{"control":"warmth","value":0.2}]}',
      '{"changes":[{"control":"warmth","value":0.2,"export":"gallery"}]}',
      '{"changes":[{"control":"warmth","value":0.2},{"control":"warmth","value":0.3}]}',
      '{"changes":[{"control":"saturation","value":1.2}]}',
      '{"changes":[{"control":"saturation","value":"0.1"}]}',
      '{"changes":[]}',
    ]) {
      expect(() => PhotoEditPlan.fromProvider(payload), throwsFormatException);
    }
  });

  test('offline shortcuts keep the source recipe and its coordinates intact',
      () {
    const base = PhotoRecipe(exposure: 2.8, contrast: 0.1);
    final edit =
        PhotoEditPlan.local('Make the photo brighter and warmer', base);
    final candidate = edit!.apply(base);
    expect(candidate.exposure, 3);
    expect(candidate.warmth, 0.3);
    expect(candidate.contrast, 0.1);
    expect(
        PhotoEditPlan.local(
            'A studio portrait in the style of an oil painting', base),
        isNull);
    expect(PhotoEditPlan.local('Warmer and cooler', base), isNull);
  });
}
