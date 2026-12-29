import 'dart:math' as math;

/// Health Sensor SDK trackers exposed by the Samsung Galaxy Watch adapter.
enum SamsungMetric {
  heartRate('heartRate', 'HEART_RATE_CONTINUOUS'),
  ppg('ppg', 'PPG_CONTINUOUS'),
  bia('bia', 'BIA_ON_DEMAND'),
  ecg('ecg', 'ECG_ON_DEMAND'),
  eda('eda', 'EDA_CONTINUOUS'),
  multiFrequencyBia('multiFrequencyBia', 'MF_BIA_ON_DEMAND'),
  skinTemperature('skinTemperature', 'SKIN_TEMPERATURE_CONTINUOUS'),
  spo2('spo2', 'SPO2_ON_DEMAND'),
  accelerometer('accelerometer', 'ACCELEROMETER_CONTINUOUS');

  const SamsungMetric(this.wireName, this.trackerType);

  /// Stable name used by the Flutter/Kotlin channel contract.
  final String wireName;

  /// Samsung Health Sensor SDK tracker enum name.
  final String trackerType;

  static SamsungMetric fromWireName(String value) => values.firstWhere(
    (metric) => metric.wireName == value,
    orElse: () => throw FormatException('Unknown Samsung metric: $value'),
  );
}

/// Capability reported by the connected watch's Health Sensor Service.
final class MetricCapability {
  const MetricCapability({
    required this.metric,
    required this.isSupported,
    this.reason,
  });

  final SamsungMetric metric;
  final bool isSupported;
  final String? reason;

  factory MetricCapability.fromMap(Map<Object?, Object?> map) =>
      MetricCapability(
        metric: SamsungMetric.fromWireName(map['metric']! as String),
        isSupported: map['supported'] == true,
        reason: map['reason'] as String?,
      );
}

/// Events emitted by a metric subscription.
sealed class SamsungSensorEvent {
  const SamsungSensorEvent();

  factory SamsungSensorEvent.fromMap(Map<Object?, Object?> map) {
    return switch (map['type']) {
      'sample' => MetricSample.fromMap(map),
      'unavailable' => MetricUnavailable.fromMap(map),
      'status' => SensorStatus.fromMap(map),
      'error' => SensorError.fromMap(map),
      final type => throw FormatException('Unknown sensor event type: $type'),
    };
  }
}

/// A single sensor packet. [raw] preserves Samsung value-key names and values.
/// Typed getters provide commonly useful partially processed values.
final class MetricSample extends SamsungSensorEvent {
  const MetricSample({
    required this.metric,
    required this.sensorTimestampMs,
    required this.receivedAt,
    required this.raw,
  });

  final SamsungMetric metric;

  /// Samsung's original timestamp. Its clock origin is not documented here.
  final int sensorTimestampMs;

  /// Wall-clock time when the native plugin received this packet.
  final DateTime receivedAt;
  final Map<String, Object?> raw;

  factory MetricSample.fromMap(Map<Object?, Object?> map) => MetricSample(
    metric: SamsungMetric.fromWireName(map['metric']! as String),
    sensorTimestampMs: (map['sensorTimestampMs']! as num).toInt(),
    receivedAt: DateTime.fromMillisecondsSinceEpoch(
      (map['receivedAtMs']! as num).toInt(),
      isUtc: true,
    ),
    raw: Map<String, Object?>.from(map['raw']! as Map),
  );

  double? get heartRateBpm => _number('HEART_RATE')?.toDouble();
  int? get heartRateStatus => _number('HEART_RATE_STATUS')?.toInt();

  /// Samsung marks a valid heart-rate sample with status `1`.
  bool get hasValidHeartRate => heartRateStatus == 1 && (heartRateBpm ?? 0) > 0;

  /// All IBI values supplied by Samsung, including intervals with bad status.
  List<double> get ibiMs => _numbers('IBI_LIST');

  /// Samsung IBI status values, paired by index with [ibiMs].
  List<int> get ibiStatus => [
    for (final value in _numbers('IBI_STATUS_LIST')) value.toInt(),
  ];

  /// IBI values whose paired Samsung status is `0` and whose value is positive.
  List<double> get validIbiMs {
    final intervals = _numbers('IBI_LIST');
    final statuses = _numbers('IBI_STATUS_LIST');
    return [
      for (var i = 0; i < math.min(intervals.length, statuses.length); i++)
        if (statuses[i] == 0 && intervals[i] > 0) intervals[i],
    ];
  }

  /// Pulse-rate variability RMSSD from adjacent valid IBI values in this packet.
  /// This is PPG-derived PRV, not ECG-derived HRV.
  double? get prvRmssdMs {
    final intervals = _numbers('IBI_LIST');
    final statuses = _numbers('IBI_STATUS_LIST');
    var squaredDifferenceTotal = 0.0;
    var differenceCount = 0;
    for (var i = 1; i < math.min(intervals.length, statuses.length); i++) {
      final previous = intervals[i - 1];
      final current = intervals[i];
      if (statuses[i - 1] != 0 ||
          statuses[i] != 0 ||
          previous <= 0 ||
          current <= 0) {
        continue;
      }
      final difference = current - previous;
      squaredDifferenceTotal += difference * difference;
      differenceCount++;
    }
    if (differenceCount < 2) return null;
    return math.sqrt(squaredDifferenceTotal / differenceCount);
  }

  /// Raw PPG channels as supplied by the SDK, commonly integer sample lists.
  List<double> get ppgGreen => _numbers('PPG_GREEN');
  List<double> get ppgInfrared => _numbers('PPG_IR');
  List<double> get ppgRed => _numbers('PPG_RED');

  /// Convenience BIA values; all other BIA keys remain available in [raw].
  double? get bodyFatPercent => _number('BODY_FAT_RATIO')?.toDouble();
  double? get bodyFatMassKg => _number('BODY_FAT_MASS')?.toDouble();
  double? get skeletalMuscleMassKg =>
      _number('SKELETAL_MUSCLE_MASS')?.toDouble();
  double? get totalBodyWaterKg => _number('TOTAL_BODY_WATER')?.toDouble();

  Object? value(String samsungValueKey) => raw[samsungValueKey];

  num? _number(String key) => raw[key] is num ? raw[key] as num : null;

  List<double> _numbers(String key) {
    final value = raw[key];
    if (value is num) return [value.toDouble()];
    if (value is List) {
      return [
        for (final item in value)
          if (item is num) item.toDouble(),
      ];
    }
    return const [];
  }
}

/// The requested metric exists in the SDK but is unavailable on this watch.
final class MetricUnavailable extends SamsungSensorEvent {
  const MetricUnavailable({required this.metric, required this.reason});

  final SamsungMetric metric;
  final String reason;

  factory MetricUnavailable.fromMap(Map<Object?, Object?> map) =>
      MetricUnavailable(
        metric: SamsungMetric.fromWireName(map['metric']! as String),
        reason: map['reason'] as String? ?? 'Metric is not supported.',
      );
}

/// Tracker lifecycle update.
final class SensorStatus extends SamsungSensorEvent {
  const SensorStatus({required this.metric, required this.status});

  final SamsungMetric? metric;
  final String status;

  factory SensorStatus.fromMap(Map<Object?, Object?> map) => SensorStatus(
    metric: map['metric'] is String
        ? SamsungMetric.fromWireName(map['metric']! as String)
        : null,
    status: map['status']! as String,
  );
}

/// Native SDK or permission failure.
final class SensorError extends SamsungSensorEvent {
  const SensorError({required this.code, required this.message, this.metric});

  final String code;
  final String message;
  final SamsungMetric? metric;

  factory SensorError.fromMap(Map<Object?, Object?> map) => SensorError(
    code: map['code']! as String,
    message: map['message']! as String,
    metric: map['metric'] is String
        ? SamsungMetric.fromWireName(map['metric']! as String)
        : null,
  );
}

/// Immutable collection of sensor packets with CardioWatch-style summaries.
///
/// Raw packets remain available in [samples]. Heart-rate summaries only use
/// packets whose Samsung heart-rate status is valid; PRV uses only positive IBI
/// values paired with Samsung's valid IBI status.
final class SensorMeasurement {
  SensorMeasurement({
    required this.metric,
    required List<MetricSample> samples,
    this.startedAt,
    this.endedAt,
  }) : samples = List.unmodifiable(samples);

  final SamsungMetric metric;
  final List<MetricSample> samples;
  final DateTime? startedAt;
  final DateTime? endedAt;

  List<MetricSample> get heartRatePackets => List.unmodifiable([
    for (final sample in samples)
      if (sample.metric == SamsungMetric.heartRate) sample,
  ]);

  List<double> get heartRateSamples => List.unmodifiable([
    for (final sample in heartRatePackets)
      if (sample.hasValidHeartRate) sample.heartRateBpm!,
  ]);

  bool get hasValidHeartRate => heartRateSamples.isNotEmpty;

  double? get latestHeartRateBpm {
    for (final sample in heartRatePackets.reversed) {
      if (sample.hasValidHeartRate) return sample.heartRateBpm;
    }
    return null;
  }

  double? get averageHeartRateBpm {
    final valid = heartRateSamples;
    if (valid.isEmpty) return null;
    return valid.reduce((a, b) => a + b) / valid.length;
  }

  List<double> get validIbiMs => List.unmodifiable([
    for (final sample in heartRatePackets) ...sample.validIbiMs,
  ]);

  List<double> get rawIbiMs => List.unmodifiable([
    for (final sample in heartRatePackets) ...sample.ibiMs,
  ]);

  /// Session PRV-RMSSD, computed within each Samsung packet like CardioWatch.
  double? get prvRmssdMs {
    var squaredDifferenceTotal = 0.0;
    var differenceCount = 0;
    for (final sample in heartRatePackets) {
      final intervals = sample.ibiMs;
      final statuses = sample.ibiStatus;
      for (var i = 1; i < math.min(intervals.length, statuses.length); i++) {
        final previous = intervals[i - 1];
        final current = intervals[i];
        if (statuses[i - 1] != 0 ||
            statuses[i] != 0 ||
            previous <= 0 ||
            current <= 0) {
          continue;
        }
        final difference = current - previous;
        squaredDifferenceTotal += difference * difference;
        differenceCount++;
      }
    }
    if (differenceCount < 2) return null;
    return math.sqrt(squaredDifferenceTotal / differenceCount);
  }
}
