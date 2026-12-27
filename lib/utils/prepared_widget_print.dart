/// Immutable prepared ESC/POS widget raster job, including optional cut.
class PreparedWidgetPrint {
  PreparedWidgetPrint({
    required List<int> bytes,
    required this.widthDots,
    required this.heightDots,
    required this.captureDuration,
    required this.encodeDuration,
  }) : bytes = List<int>.unmodifiable(bytes);

  final List<int> bytes;
  final int widthDots;
  final int heightDots;
  final Duration captureDuration;
  final Duration encodeDuration;
}
