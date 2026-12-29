import 'package:flutter/services.dart';

import 'sensor_models.dart';

/// High-level Dart API for Samsung Health Sensor SDK on Galaxy Watch.
///
/// The host app must supply Samsung's SDK separately. Call [connect], listen to
/// [events], then [start] metrics. Unsupported metrics arrive as
/// [MetricUnavailable] events and are never replaced with sample data.
final class SamsungWatchMetrics {
  SamsungWatchMetrics({MethodChannel? methods, EventChannel? eventChannel})
    : _methods = methods ?? const MethodChannel(_methodChannelName),
      _eventChannel = eventChannel ?? const EventChannel(_eventChannelName);

  static const _methodChannelName = 'dev.nme.samsung_watch_metrics/methods';
  static const _eventChannelName = 'dev.nme.samsung_watch_metrics/events';

  final MethodChannel _methods;
  final EventChannel _eventChannel;

  /// Stream of typed samples, capability failures, status, and errors.
  late final Stream<SamsungSensorEvent> _events = _eventChannel
      .receiveBroadcastStream()
      .map(
        (event) => SamsungSensorEvent.fromMap(
          Map<Object?, Object?>.from(event as Map),
        ),
      );

  Stream<SamsungSensorEvent> get events => _events;

  /// Samples for one metric, including raw packet data and typed getters.
  Stream<MetricSample> samplesFor(SamsungMetric metric) => _events
      .where((event) => event is MetricSample && event.metric == metric)
      .cast<MetricSample>();

  /// Callback-style stream for unsupported sensor requests.
  Stream<MetricUnavailable> get unavailableMetrics => _events
      .where((event) => event is MetricUnavailable)
      .cast<MetricUnavailable>();

  /// Connects to Health Sensor Service on the watch.
  Future<void> connect() => _methods.invokeMethod<void>('connect');

  /// Returns tracker support reported by this watch's Health Sensor Service.
  Future<List<MetricCapability>> getCapabilities() async {
    final result = await _methods.invokeListMethod<Object?>('getCapabilities');
    return [
      for (final item in result ?? const <Object?>[])
        MetricCapability.fromMap(Map<Object?, Object?>.from(item as Map)),
    ];
  }

  /// Starts one Samsung tracker. Listen to [events] first to receive samples.
  ///
  /// Returns `false` and emits [MetricUnavailable] if this watch does not
  /// advertise the tracker. Runtime permission or SDK failures emit
  /// [SensorError] and complete with a platform exception.
  Future<bool> start(SamsungMetric metric) async =>
      await _methods.invokeMethod<bool>('startMetric', {
        'metric': metric.wireName,
      }) ??
      false;

  /// Stops the specified metric tracker.
  Future<void> stop(SamsungMetric metric) =>
      _methods.invokeMethod<void>('stopMetric', {'metric': metric.wireName});

  /// Stops all active trackers and releases Health Sensor Service.
  Future<void> disconnect() => _methods.invokeMethod<void>('disconnect');
}
