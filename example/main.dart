import 'package:flutter/foundation.dart';
import 'package:samsung_watch_metrics/samsung_watch_metrics.dart';

Future<void> main() async {
  final sensor = SamsungWatchMetrics();
  final events = sensor.events.listen((event) {
    switch (event) {
      case MetricSample(:final metric, :final raw):
        debugPrint('${metric.wireName}: $raw');
      case MetricUnavailable(:final metric, :final reason):
        debugPrint('${metric.wireName} unavailable: $reason');
      case SensorStatus(:final status):
        debugPrint('status: $status');
      case SensorError(:final code, :final message):
        debugPrint('$code: $message');
    }
  });

  await sensor.connect();
  final capabilities = await sensor.getCapabilities();
  for (final capability in capabilities) {
    debugPrint('${capability.metric.wireName}: ${capability.isSupported}');
  }
  await sensor.start(SamsungMetric.heartRate);

  // In a watch app, stop these when the measurement UI closes.
  await Future<void>.delayed(const Duration(seconds: 10));
  await sensor.disconnect();
  await events.cancel();
}
