import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer_example/lab_job.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final protocol in LabProtocol.values) {
    for (final sample in LabSample.values) {
      test('${protocol.label} / ${sample.label}: one bounded job', () async {
        final job = await buildLabJob(protocol, sample);
        expect(job.bytes, isNotEmpty);
        expect(job.bytes.every((byte) => byte >= 0 && byte <= 255), isTrue);
        expect(job.hex.split(' ').length, job.bytes.length);
        expect(job.bytes.length, lessThan(10000));
        expect(() => job.bytes.add(0), throwsUnsupportedError);
        if (protocol == LabProtocol.escPos) {
          expect(job.bytes.take(2), [27, 64]);
          return;
        }
        final command = ascii.decode(job.bytes);
        switch (protocol) {
          case LabProtocol.tspl:
            expect(command, startsWith('SIZE 48 mm,'));
            expect(command, endsWith('PRINT 1,1\r\n'));
            expect(RegExp(r'PRINT 1,1').allMatches(command).length, 1);
            break;
          case LabProtocol.cpcl:
            expect(command, startsWith('! 0 200 200 '));
            expect(command, endsWith('PRINT\r\n'));
            expect(RegExp(r'\r\nPRINT\r\n').allMatches(command).length, 1);
            break;
          case LabProtocol.zpl:
            expect(command, startsWith('^XA\r\n'));
            expect(command, endsWith('^PQ1\r\n^XZ\r\n'));
            expect(RegExp(r'\^XZ').allMatches(command).length, 1);
            break;
          case LabProtocol.escPos:
            break;
        }
        if (sample == LabSample.qr || sample == LabSample.delivery) {
          expect(command, contains(labQr));
          expect(
            command,
            contains(switch (protocol) {
              LabProtocol.tspl => 'QRCODE ',
              LabProtocol.cpcl => 'B QR ',
              LabProtocol.zpl => '^BQN',
              LabProtocol.escPos => '',
            }),
          );
        }
        if (sample == LabSample.product || sample == LabSample.barcode) {
          expect(command, contains(labBarcode));
        }
      });
    }
  }
}
