import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_atlas.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HudTokens intensity', () {
    test('levels are strictly ordered focus > primary > secondary > rule > '
        'ghost > off', () {
      expect(HudTokens.intensityFocus,
          greaterThan(HudTokens.intensityPrimary));
      expect(HudTokens.intensityPrimary,
          greaterThan(HudTokens.intensitySecondary));
      expect(HudTokens.intensitySecondary,
          greaterThan(HudTokens.intensityRule));
      expect(HudTokens.intensityRule, greaterThan(HudTokens.intensityGhost));
      expect(HudTokens.intensityGhost, greaterThan(HudTokens.intensityOff));
    });

    test('levels stay within the G2 0..15 range', () {
      for (final level in [
        HudTokens.intensityFocus,
        HudTokens.intensityPrimary,
        HudTokens.intensitySecondary,
        HudTokens.intensityRule,
        HudTokens.intensityGhost,
        HudTokens.intensityOff,
      ]) {
        expect(level, inInclusiveRange(0, HudTokens.intensityMax));
      }
    });
  });

  group('HudTokens calibration constraints (B0b)', () {
    test('tokens are no longer provisional', () {
      expect(HudTokens.isProvisional, isFalse);
    });

    test('high-visibility content tokens never drop below the L6 floor', () {
      for (final level in [
        HudTokens.intensityFocus,
        HudTokens.intensityPrimary,
        HudTokens.intensitySecondary,
      ]) {
        expect(level,
            greaterThanOrEqualTo(HudTokens.intensityHighVisibilityFloor));
      }
    });

    test('rule and secondary strokes stay at or below the L7 cap', () {
      expect(HudTokens.intensitySecondary,
          lessThanOrEqualTo(HudTokens.strokeIntensityCap));
      expect(HudTokens.intensityRule,
          lessThanOrEqualTo(HudTokens.strokeIntensityCap));
      expect(HudTokens.hairlineMinIntensity,
          lessThanOrEqualTo(HudTokens.strokeIntensityCap));
    });

    test('high-visibility floor sits inside the intensity ladder', () {
      expect(HudTokens.intensityHighVisibilityFloor,
          inInclusiveRange(HudTokens.intensityGhost, HudTokens.intensityMax));
    });
  });

  group('HudTokens text mapping', () {
    test('mapped text levels stay at least textLevelMinSeparation apart', () {
      expect(
        HudTokens.textLevelFocus - HudTokens.textLevelSecondary,
        greaterThanOrEqualTo(HudTokens.textLevelMinSeparation),
      );
    });

    test('text levels stay within the 0..4 textColor range', () {
      expect(HudTokens.textLevelFocus, inInclusiveRange(0, 4));
      expect(HudTokens.textLevelSecondary, inInclusiveRange(0, 4));
    });
  });

  group('HudTokens grid', () {
    // Region heights assume the calibrated conservative 16 px top/bottom
    // safe margin (safeMarginMax): 16+32+224+16 = 288, and 16+32+192+32+16
    // = 288. If a future margin change lowers it, body heights grow to
    // keep the canvas filled (see G2_HUD_DESIGN_SYSTEM.md §2.2).
    test('header + body + safe margins fills the canvas without a footer', () {
      expect(
        2 * HudTokens.safeMarginMax +
            HudTokens.headerRowHeight +
            HudTokens.bodyHeight,
        HudTokens.canvasHeight,
      );
    });

    test('header + body + footer + safe margins fills the canvas', () {
      expect(
        2 * HudTokens.safeMarginMax +
            HudTokens.headerRowHeight +
            HudTokens.bodyHeightWithFooter +
            HudTokens.footerRowHeight,
        HudTokens.canvasHeight,
      );
    });

    test('a footer costs exactly the body height difference', () {
      expect(
        HudTokens.bodyHeight - HudTokens.bodyHeightWithFooter,
        HudTokens.footerRowHeight,
      );
    });

    test('2x2 tiles exactly fill the body with and without a footer', () {
      expect(HudTokens.tileHeight * 2, HudTokens.bodyHeight);
      expect(HudTokens.tileHeightWithFooter * 2, HudTokens.bodyHeightWithFooter);
      expect(HudTokens.tileWidth * 2, HudTokens.canvasWidth);
    });

    test('body splits span the canvas width', () {
      expect(HudTokens.bodySplitHalf * 2, HudTokens.canvasWidth);
      expect(HudTokens.bodySplitThird * 3, HudTokens.canvasWidth);
    });

    test('grid values divide by the base unit', () {
      for (final value in [
        HudTokens.headerRowHeight,
        HudTokens.footerRowHeight,
        HudTokens.bodyHeight,
        HudTokens.bodyHeightWithFooter,
        HudTokens.bodySplitHalf,
        HudTokens.bodySplitThird,
        HudTokens.tileWidth,
        HudTokens.tileHeight,
        HudTokens.tileHeightWithFooter,
        HudTokens.safeMarginMin,
        HudTokens.safeMarginMax,
      ]) {
        expect(value % HudTokens.baseUnit, 0, reason: '$value not on grid');
      }
    });
  });

  group('HudTokens strokes and budget', () {
    test('lit budget target is at or below the hard cap and within 0..1', () {
      expect(HudTokens.litBudgetTarget,
          lessThanOrEqualTo(HudTokens.litBudgetHardCap));
      expect(HudTokens.litBudgetTarget, inInclusiveRange(0.0, 1.0));
      expect(HudTokens.litBudgetHardCap, inInclusiveRange(0.0, 1.0));
    });

    test('hairline floor is rule intensity or brighter', () {
      expect(HudTokens.hairlineMinIntensity,
          greaterThanOrEqualTo(HudTokens.intensityRule));
    });
  });

  group('HudTokens raster typography', () {
    test('size ranges are ordered and internally consistent', () {
      // The type scale ascends and every raster size is pinned to the atlas
      // face that actually draws it.
      expect(HudTokens.rasterLabelPx, lessThan(HudTokens.rasterStatusPx));
      expect(HudTokens.rasterStatusPx, lessThan(HudTokens.rasterValuePx));
      expect(HudTokens.rasterValuePx, lessThan(HudTokens.rasterHeroPx));
      expect(atlasFaceLabel.size, HudTokens.rasterLabelPx);
      expect(atlasFaceStatus.size, HudTokens.rasterStatusPx);
      expect(atlasFaceValue.size, HudTokens.rasterValuePx);
      expect(atlasFaceHero.size, HudTokens.rasterHeroPx);
      expect(atlasFaceBody.size, HudTokens.firmwareTextPreviewPx);
      final iconSizes = <int>{
        for (final entry in atlasIcons.entries)
          if (!entry.key.startsWith('gesture-')) entry.value.size,
      };
      expect(iconSizes, HudTokens.iconSizesPx.toSet());
      final glyphSizes = <int>{
        for (final entry in atlasIcons.entries)
          if (entry.key.startsWith('gesture-')) entry.value.size,
      };
      expect(glyphSizes, HudTokens.gestureGlyphSizesPx.toSet());
    });
  });

  group('HudTokens icons', () {
    test('icons and glyphs are drawn at native, even pixel sizes', () {
      // Direction B: Phosphor duotone at 20/24/32 and gesture glyphs at
      // 16/20/24 (P21), drawn unscaled; the atlas pins them above.
      expect(HudTokens.iconSizesPx, [20, 24, 32]);
      expect(HudTokens.gestureGlyphSizesPx, [16, 20, 24]);
      for (final size in <int>[
        ...HudTokens.iconSizesPx,
        ...HudTokens.gestureGlyphSizesPx,
      ]) {
        expect(size.isEven, isTrue);
      }
    });
  });
}