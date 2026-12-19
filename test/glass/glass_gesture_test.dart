import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeGestureKind', () {
    test('maps the G2/R1 wire types', () {
      expect(normalizeGestureKind(0), GestureKind.singleTap);
      expect(normalizeGestureKind(1), GestureKind.swipeUp);
      expect(normalizeGestureKind(2), GestureKind.swipeDown);
      expect(normalizeGestureKind(3), GestureKind.doubleTap);
    });

    test('maps hold_start (9) to longPress', () {
      // B0b probe 9 proved ordered, unconsumed 9/10 pairs on the temple;
      // the hold binds to the §6 v3.1 focus action.
      expect(normalizeGestureKind(9), GestureKind.longPress);
    });

    test('hold_release (10) normalizes to unknown', () {
      // The release is the matching half of a start/release pair consumed
      // by driver-side pairing; it must not surface as a second gesture.
      expect(normalizeGestureKind(10), GestureKind.unknown);
    });

    test('falls back to the device name', () {
      expect(
        normalizeGestureKind(99, deviceName: 'single_tap'),
        GestureKind.singleTap,
      );
      expect(
        normalizeGestureKind(99, deviceName: 'Double Tap'),
        GestureKind.doubleTap,
      );
    });

    test('unknown codes degrade without throwing', () {
      expect(normalizeGestureKind(99), GestureKind.unknown);
      expect(normalizeGestureKind(-1), GestureKind.unknown);
    });
  });
}
