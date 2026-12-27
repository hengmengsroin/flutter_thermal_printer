/// Explicit per-job Web Bluetooth transfer tuning.
///
/// The legacy safe default remains a 20-byte write and 10ms extra pause for
/// longData. Only use a tuned setting after a controlled physical print test.
/// GATT acknowledgment confirms transport handoff, not completed printing.
/// No-response-only devices reject tuned jobs before the first write.
class WebBleTransferOptions {
  const WebBleTransferOptions({
    required this.chunkSize,
    required this.interChunkDelay,
  });

  /// Requested ATT payload bytes, not an advertised/negotiated MTU.
  /// Browser/device compatibility is not guaranteed beyond 20 bytes.
  final int chunkSize;

  /// Extra pause after each acknowledged write, including the last chunk.
  final Duration interChunkDelay;

  void validate() {
    if (chunkSize < 1 || chunkSize > 512) {
      throw ArgumentError.value(
        chunkSize,
        'chunkSize',
        'must be in 1..512 bytes',
      );
    }
    if (interChunkDelay < Duration.zero ||
        interChunkDelay > const Duration(milliseconds: 100)) {
      throw ArgumentError.value(
        interChunkDelay,
        'interChunkDelay',
        'must be in 0..100ms',
      );
    }
  }
}
