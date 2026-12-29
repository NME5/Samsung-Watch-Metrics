import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samsung_watch_metrics/samsung_watch_metrics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('dev.nme.samsung_watch_metrics/methods');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'connect' => null,
            'getCapabilities' => [
              {'metric': 'heartRate', 'supported': true, 'reason': null},
              {
                'metric': 'bia',
                'supported': false,
                'reason': 'BIA is unavailable on this watch.',
              },
            ],
            'startMetric' =>
              (call.arguments as Map<Object?, Object?>)['metric'] ==
                  'heartRate',
            'stopMetric' => null,
            'disconnect' => null,
            _ => throw MissingPluginException(
              'Unexpected call: ${call.method}',
            ),
          };
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
  });

  test(
    'connects, checks capabilities, starts/stops metrics and disconnects',
    () async {
      final sensor = SamsungWatchMetrics(methods: methodChannel);

      await sensor.connect();
      final capabilities = await sensor.getCapabilities();
      final started = await sensor.start(SamsungMetric.heartRate);
      final unsupported = await sensor.start(SamsungMetric.bia);
      await sensor.stop(SamsungMetric.heartRate);
      await sensor.disconnect();

      expect(capabilities.map((item) => item.isSupported), [true, false]);
      expect(started, isTrue);
      expect(unsupported, isFalse);
      expect(calls.map((call) => call.method), [
        'connect',
        'getCapabilities',
        'startMetric',
        'startMetric',
        'stopMetric',
        'disconnect',
      ]);
      expect(calls[2].arguments, {'metric': 'heartRate'});
      expect(calls[4].arguments, {'metric': 'heartRate'});
    },
  );
}
