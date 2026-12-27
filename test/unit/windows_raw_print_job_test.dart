import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/Windows/raw_print_job.dart';

void main() {
  const steps = [
    'open',
    'startDocument',
    'startPage',
    'write',
    'endPage',
    'endDocument',
  ];

  for (final failure in <String?>[null, ...steps]) {
    test('RAW job stops at ${failure ?? 'acceptance'} and cleans up once', () {
      final calls = <String>[];
      bool call(String step) {
        calls.add(step);
        return step != failure;
      }

      final accepted = runRawPrinterJob(
        open: () => call('open'),
        startDocument: () => call('startDocument'),
        startPage: () => call('startPage'),
        write: () => call('write'),
        endPage: () => call('endPage'),
        endDocument: () => call('endDocument'),
        abort: () {
          call('abort');
        },
        close: () {
          call('close');
        },
      );
      expect(accepted, failure == null);
      if (failure == null) {
        expect(calls, [...steps, 'close']);
      } else {
        final failedStep = steps.indexOf(failure);
        expect(calls, [
          ...steps.take(failedStep + 1),
          if (failedStep >= 2) 'abort',
          if (failedStep >= 1) 'close',
        ]);
      }
      expect(
        calls.where((step) => step == 'write').length,
        lessThanOrEqualTo(1),
      );
    });
  }

  test('a throwing write still aborts and closes even if abort throws', () {
    final calls = <String>[];
    final error = StateError('write failed');
    expect(
      () => runRawPrinterJob(
        open: () => true,
        startDocument: () => true,
        startPage: () => true,
        write: () {
          calls.add('write');
          throw error;
        },
        endPage: () => fail('must not end partial page'),
        endDocument: () => fail('must not commit partial job'),
        abort: () {
          calls.add('abort');
          throw StateError('abort failed');
        },
        close: () {
          calls.add('close');
        },
      ),
      throwsA(same(error)),
    );
    expect(calls, ['write', 'abort', 'close']);
  });

  test('a close error after acceptance must not invite a duplicate print', () {
    var writeCount = 0;
    expect(
      runRawPrinterJob(
        open: () => true,
        startDocument: () => true,
        startPage: () => true,
        write: () {
          writeCount++;
          return true;
        },
        endPage: () => true,
        endDocument: () => true,
        abort: () => fail('must not abort an accepted job'),
        close: () => throw StateError('close failed'),
      ),
      isTrue,
    );
    expect(writeCount, 1);
  });
}
