import 'package:image/image.dart' as img;

/// Validate the physical printhead width before acquiring expensive raster data.
void validateRasterWidth(int? maxWidthDots) {
  if (maxWidthDots != null && (maxWidthDots <= 0 || maxWidthDots % 8 != 0)) {
    throw ArgumentError.value(
      maxWidthDots,
      'maxWidthDots',
      'Expected a positive multiple of eight',
    );
  }
}

/// Legacy byte-alignment is unchanged; optional width cap downsizes to fit
/// without stretching, cropping or enlarging a narrower raster.
img.Image fitWidgetRaster(img.Image image, {int? maxWidthDots}) {
  validateRasterWidth(maxWidthDots);
  if (maxWidthDots != null && image.width > maxWidthDots) {
    return img.copyResize(image, width: maxWidthDots);
  }
  final alignedWidth = (image.width + 7) ~/ 8 * 8;
  return alignedWidth == image.width
      ? image
      : img.copyResize(image, width: alignedWidth);
}
