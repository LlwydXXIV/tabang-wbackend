import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/widgets/digos_vector_map.dart';
import 'package:tabang/theme.dart';

/// Applies a Flutter [ColorFilter.matrix] (3x5, 0–255 offsets) to an RGB
/// triple and clamps the result, mirroring what the raster layer renders.
List<double> _apply(List<double> matrix, List<double> rgb) {
  return [
    for (var row = 0; row < 3; row++)
      (matrix[row * 5] * rgb[0] +
              matrix[row * 5 + 1] * rgb[1] +
              matrix[row * 5 + 2] * rgb[2] +
              matrix[row * 5 + 4])
          .clamp(0.0, 255.0),
  ];
}

void main() {
  group('dark tile imagery', () {
    test('uses the same familiar raster treatment as light mode', () {
      expect(
        DigosMapColors.darkTileFilter,
        DigosMapColors.lightTileFilter,
      );
    });
  });

  group('dark map canvas', () {
    test('the canvas stays neutral or warm, never blue', () {
      // The blue-navy gradient the map used before read as a different product
      // next to the shell's dark surfaces, so blue must never be the strongest
      // channel: the canvas may be warm charcoal or a flat neutral grey.
      for (final gradient in [
        DigosMapColors.paperGradientDark,
        DigosMapColors.outsideGradientDark,
      ]) {
        for (final colour in gradient.colors) {
          expect(colour.b, lessThanOrEqualTo(colour.r));
          expect(colour.b, lessThanOrEqualTo(colour.g));
        }
      }
    });

    test('dark barangay outlines stay legible', () {
      // Faint terracotta on a near-black raster made the cutouts disappear, so
      // the dark outline is a bright, opaque tone.
      const border = DigosMapColors.internalBorderDark;
      final luminance =
          0.2126 * border.r + 0.7152 * border.g + 0.0722 * border.b;
      expect(luminance, greaterThan(0.5));
    });
  });

  group('light map canvas', () {
    test('the canvas and the outside mask are plain white', () {
      // The base map must not pick up an off-white, beige or blue cast; both
      // stops of each light gradient are pure white.
      const white = Color(0xFFFFFFFF);
      expect(DigosMapColors.paperGradient.colors, [white, white]);
      expect(DigosMapColors.outsideGradient.colors, [white, white]);
    });

    test('light tiles keep rivers blue and parks green while staying pale', () {
      const filter = DigosMapColors.lightTileFilter;

      // The base is the familiar street map, softened so it sits behind the
      // data layers rather than competing with them.
      // Water must stay blue: B > G > R.
      final water = _apply(filter, [125, 168, 215]);
      expect(water[2], greaterThan(water[1]));
      expect(water[1], greaterThan(water[0]));

      // Parks stay green: G is the strongest channel.
      final forest = _apply(filter, [173, 209, 158]);
      expect(forest[1], greaterThan(forest[0]));
      expect(forest[1], greaterThan(forest[2]));

      // Main roads keep their warm tint: R > G > B.
      final road = _apply(filter, [230, 138, 92]);
      expect(road[0], greaterThan(road[1]));
      expect(road[1], greaterThan(road[2]));

      // The OSM-France style draws trunk roads in yellow, which clashed with
      // the app's crimson palette. After the filter the yellow stripe must land
      // on a pale sand tone: bright, and with little channel spread.
      final trunk = _apply(filter, [255, 224, 160]);
      final trunkSpread =
          trunk.reduce((a, b) => a > b ? a : b) -
          trunk.reduce((a, b) => a < b ? a : b);
      expect(trunkSpread, lessThanOrEqualTo(60));
      for (final channel in trunk) {
        expect(channel, greaterThan(180), reason: 'trunk roads stay pale');
      }

      // Nothing is allowed to get darker than a light base map; the tint only
      // softens the palette instead of draining it to grey.
      for (final colour in [water, forest, road, trunk]) {
        for (final channel in colour) {
          expect(channel, greaterThan(100), reason: 'base must read pale');
        }
      }

      // White land stays essentially white.
      final white = _apply(filter, [255, 255, 255]);
      for (final channel in white) {
        expect(channel, greaterThanOrEqualTo(235));
      }
    });

    test('barangay outlines use the deeper opaque terracotta', () {
      expect(DigosMapColors.internalBorder, const Color(0xFF7F271E));
      expect(DigosMapColors.cityBorder, const Color(0xFF5A1512));
    });
  });

  group('outside city mask', () {
    test('punches the city ring out of the canvas rectangle', () {
      // Regression: the mask used to be built with
      // `Path.combine(PathOperation.difference, ...)`, which lost the hole on
      // the web renderer at city-wide zoom — the mask covered the whole
      // viewport and hid the raster base. The even-odd path must keep the hole.
      const size = Size(400, 400);
      const ring = [
        Offset(100, 100),
        Offset(300, 100),
        Offset(300, 300),
        Offset(100, 300),
      ];

      final mask = DigosVectorMap.outsideCityMaskPath(size, ring);

      // The ring interior is a hole: the mask must not cover it.
      expect(mask.contains(const Offset(200, 200)), isFalse);
      // Everything outside the ring is masked.
      expect(mask.contains(const Offset(50, 200)), isTrue);
      expect(mask.contains(const Offset(350, 350)), isTrue);
      // The path still spans the canvas so the margins can be hidden.
      expect(mask.getBounds(), const Rect.fromLTRB(0, 0, 400, 400));
    });

    test('keeps the hole for a city-wide camera', () {
      // At the desktop fit (~2 km) the ring is only a fraction of the canvas;
      // this is the exact case that turned into a full-viewport cover.
      const size = Size(1234, 1199);
      const ring = [
        Offset(430, 237),
        Offset(804, 237),
        Offset(804, 962),
        Offset(430, 962),
      ];

      final mask = DigosVectorMap.outsideCityMaskPath(size, ring);

      expect(mask.contains(const Offset(617, 600)), isFalse);
      expect(mask.contains(const Offset(10, 10)), isTrue);
      expect(mask.contains(const Offset(1200, 1180)), isTrue);
    });
  });
  group('dark app palette', () {
    test('all Material semantic and surface roles are grayscale', () {
      final scheme = TabangTheme.dark.colorScheme;
      final colors = [
        scheme.primary,
        scheme.onPrimary,
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        scheme.secondary,
        scheme.onSecondary,
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
        scheme.tertiary,
        scheme.onTertiary,
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
        scheme.error,
        scheme.onError,
        scheme.errorContainer,
        scheme.onErrorContainer,
        scheme.surface,
        scheme.onSurface,
        scheme.surfaceDim,
        scheme.surfaceBright,
        scheme.surfaceContainerLowest,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
        scheme.outline,
        scheme.outlineVariant,
        scheme.inverseSurface,
        scheme.onInverseSurface,
        scheme.inversePrimary,
        scheme.surfaceTint,
      ];

      for (final color in colors) {
        expect((color.r * 255).round(), (color.g * 255).round(), reason: 'red/green differ for $color');
        expect((color.g * 255).round(), (color.b * 255).round(), reason: 'green/blue differ for $color');
      }
    });
  });

}
