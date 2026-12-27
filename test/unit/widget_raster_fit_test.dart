import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/utils/widget_raster_fit.dart';
import 'package:image/image.dart' as img;

void main() {
  test('unaltered default when raster is already byte-aligned', () {
    final image = img.Image(width: 720, height: 298);
    expect(fitWidgetRaster(image), same(image));
  });
  test('legacy unaligned raster still rounds to next multiple of eight', () {
    final image = img.Image(width: 719, height: 298);
    expect(fitWidgetRaster(image).width, 720);
  });
  test('calibrated cap proportionally fits actual sample dimensions', () {
    final image = img.Image(width: 720, height: 298);
    final fitted = fitWidgetRaster(image, maxWidthDots: 576);
    expect(fitted.width, 576);
    expect(fitted.height, closeTo(238.4, 1));
    expect(
      fitted.width ~/ 8 * fitted.height,
      lessThan(image.width ~/ 8 * image.height),
    );
  });
  test('cap never enlarges already aligned narrow raster', () {
    final image = img.Image(width: 384, height: 120);
    expect(fitWidgetRaster(image, maxWidthDots: 576), same(image));
  });
  test('invalid calibrated width fails before raster work', () {
    for (final width in [0, -8, 575, 577]) {
      expect(() => validateRasterWidth(width), throwsArgumentError);
    }
  });
}
