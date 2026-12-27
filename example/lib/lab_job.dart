// Synthetic, bounded test jobs; this is not a generic printer-language renderer.
import 'dart:convert';

import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';

enum LabProtocol {
  escPos('ESC/POS'),
  tspl('TSPL / TSPL2'),
  cpcl('CPCL'),
  zpl('ZPL');

  const LabProtocol(this.label);
  final String label;
}

enum LabSample {
  receipt('Invoice / receipt'),
  delivery('Delivery label'),
  product('Product label'),
  prescription('Prescription label'),
  text('Text and alignment'),
  barcode('Code 128'),
  qr('QR code'),
  calibration('Calibration pattern'),
  long('Long print (20 lines)');

  const LabSample(this.label);
  final String label;
}

const labBarcode = 'SKU1234';
const labQr = 'TEST-001';

class LabJob {
  LabJob({
    required this.protocol,
    required this.sample,
    required List<int> bytes,
    required this.lines,
    required this.media,
  }) : bytes = List<int>.unmodifiable(bytes);

  final LabProtocol protocol;
  final LabSample sample;
  final List<int> bytes;
  final List<String> lines;
  final String media;

  String get hex => bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');

  bool get longData => sample == LabSample.long;
}

List<String> sampleLines(LabSample sample) => switch (sample) {
  LabSample.receipt => const [
    'TEST RECEIPT',
    'Apple       1.00',
    'Banana      0.50',
    'TOTAL       1.50',
    'DEMO - NOT A SALE',
  ],
  LabSample.delivery => const [
    'TEST DELIVERY',
    'ORDER TEST-001',
    'DEMO CUSTOMER',
    'NO REAL ADDRESS',
  ],
  LabSample.product => const ['TEST PRODUCT', 'DEMO SOAP', 'PRICE 1.50'],
  LabSample.prescription => const [
    'TEST LABEL',
    'NOT A PRESCRIPTION',
    'SYNTHETIC DATA ONLY',
    'NO MEDICAL DIRECTIONS',
  ],
  LabSample.text => const [
    'TEXT TEST',
    'ABCDEFGHIJKLMNOPQRSTUVWXYZ',
    '0123456789',
    'LEFT / CENTER / RIGHT',
  ],
  LabSample.barcode => const ['CODE 128 TEST', labBarcode],
  LabSample.qr => const ['QR TEST', labQr],
  LabSample.calibration => const [
    'CALIBRATION TEST',
    'CHECK MARGINS',
    'CHECK SOLID BLACK',
    'CHECK WHITE SPACE',
  ],
  LabSample.long => List<String>.unmodifiable([
    'LONG PRINT TEST',
    for (int i = 1; i <= 20; i++) 'Sample line ${i.toString().padLeft(2, '0')}',
    'END OF TEST',
  ]),
};

Future<LabJob> buildLabJob(
  LabProtocol protocol,
  LabSample sample, {
  PaperSize paperSize = PaperSize.mm58,
  bool cut = false,
}) async {
  final lines = sampleLines(sample);
  final hasQr = sample == LabSample.qr || sample == LabSample.delivery;
  final hasBarcode = sample == LabSample.barcode || sample == LabSample.product;
  if (protocol == LabProtocol.escPos) {
    final generator = Generator(paperSize, await CapabilityProfile.load());
    final bytes = <int>[
      ...generator.reset(),
      for (var i = 0; i < lines.length; i++)
        ...generator.text(
          lines[i],
          styles: PosStyles(
            bold: i == 0,
            align: sample == LabSample.text && i == 2
                ? PosAlign.center
                : sample == LabSample.text && i == 3
                ? PosAlign.right
                : PosAlign.left,
          ),
        ),
      if (hasBarcode)
        ...generator.barcode(
          Barcode.code128('{B$labBarcode'.split('')),
          width: 2,
          height: 56,
        ),
      if (hasQr) ...generator.qrcode(labQr),
      if (sample == LabSample.calibration) ...generator.hr(),
      ...generator.feed(2),
      if (cut) ...generator.cut(),
    ];
    return LabJob(
      protocol: protocol,
      sample: sample,
      bytes: bytes,
      lines: lines,
      media: paperSize == PaperSize.mm58
          ? '58 mm receipt roll'
          : '80 mm receipt roll',
    );
  }

  // 384 x 320 dots at nominal 8 dots/mm (203 dpi class). Longer
  // samples request a single 120 mm label, not an unbounded batch.
  final height = sample == LabSample.long ? 960 : 320;
  final heightMm = height ~/ 8;
  final commands = <String>[];
  switch (protocol) {
    case LabProtocol.tspl:
      commands.addAll(['SIZE 48 mm,$heightMm mm', 'GAP 2 mm,0 mm', 'CLS']);
      for (var i = 0; i < lines.length; i++) {
        commands.add('TEXT 24,${24 + i * 32},"2",0,1,1,"${lines[i]}"');
      }
      if (hasBarcode) {
        commands.add('BARCODE 48,156,"128",56,1,0,2,2,"$labBarcode"');
      }
      if (hasQr) {
        commands.add('QRCODE 48,156,M,4,A,0,"$labQr"');
      }
      if (sample == LabSample.calibration) {
        commands.addAll(['BOX 8,8,375,311,2', 'BAR 40,180,80,40']);
      }
      commands.add('PRINT 1,1');
      break;
    case LabProtocol.cpcl:
      commands.addAll(['! 0 200 200 $height 1', 'PAGE-WIDTH 384']);
      for (var i = 0; i < lines.length; i++) {
        commands.add('TEXT 0 0 24 ${24 + i * 32} ${lines[i]}');
      }
      if (hasBarcode) {
        commands.add('BARCODE 128 2 1 56 48 156 $labBarcode');
      }
      if (hasQr) {
        commands.addAll(['B QR 48 156 M 2 U 4', 'MA,$labQr', 'ENDQR']);
      }
      if (sample == LabSample.calibration) {
        commands.addAll(['BOX 8 8 375 311 2', 'LINE 40 200 120 200 40']);
      }
      commands.add('PRINT');
      break;
    case LabProtocol.zpl:
      commands.addAll(['^XA', '^PW384', '^LL$height', '^LH0,0']);
      for (var i = 0; i < lines.length; i++) {
        commands.add('^FO24,${24 + i * 32}^A0N,24,12^FD${lines[i]}^FS');
      }
      if (hasBarcode) {
        commands.add('^FO48,156^BY2^BCN,56,Y,N,N^FD$labBarcode^FS');
      }
      if (hasQr) {
        commands.add('^FO48,156^BQN,2,4^FDMA,$labQr^FS');
      }
      if (sample == LabSample.calibration) {
        commands.addAll(['^FO8,8^GB368,304,2^FS', '^FO40,180^GB80,40,40^FS']);
      }
      commands.addAll(['^PQ1', '^XZ']);
      break;
    case LabProtocol.escPos:
      throw StateError('ESC/POS handled above');
  }
  return LabJob(
    protocol: protocol,
    sample: sample,
    bytes: ascii.encode('${commands.join('\r\n')}\r\n'),
    lines: lines,
    media: '48 × $heightMm mm label (nominal 203 dpi; CPCL header 200)',
  );
}
