import 'package:flutter_test/flutter_test.dart';
import 'package:samsung_watch_metrics/samsung_watch_metrics.dart';

void main() {
  group('MetricSample', () {
    test('preserves SDK timestamp and reads typed heart-rate values', () {
      final sample = MetricSample.fromMap({
        'type': 'sample',
        'metric': 'heartRate',
        'sensorTimestampMs': 1234,
        'receivedAtMs': 1700000000000,
        'raw': {'HEART_RATE': 72, 'HEART_RATE_STATUS': 1},
      });

      expect(sample.sensorTimestampMs, 1234);
      expect(sample.receivedAt, DateTime.utc(2023, 11, 14, 22, 13, 20));
      expect(sample.heartRateBpm, 72);
      expect(sample.hasValidHeartRate, isTrue);
    });

    test('filters IBI by paired Samsung status and calculates packet PRV', () {
      final sample = _sample(
        heartRate: 76,
        heartRateStatus: 1,
        ibi: [800, 820, 810, 830],
        ibiStatus: [0, 0, 0, 0],
      );

      expect(sample.ibiMs, [800, 820, 810, 830]);
      expect(sample.validIbiMs, [800, 820, 810, 830]);
      expect(sample.prvRmssdMs, closeTo(17.320508, 0.00001));
    });

    test('rejects invalid and nonpositive IBI values for summaries', () {
      final sample = _sample(
        heartRate: 75,
        heartRateStatus: 1,
        ibi: [800, 0, 810, -4],
        ibiStatus: [0, 0, 1, 0],
      );

      expect(sample.validIbiMs, [800]);
      expect(sample.prvRmssdMs, isNull);
    });
  });

  group('SensorMeasurement', () {
    test('matches CardioWatch valid BPM average and session PRV rules', () {
      final measurement = SensorMeasurement(
        metric: SamsungMetric.heartRate,
        samples: [
          _sample(
            heartRate: 70,
            heartRateStatus: 1,
            ibi: [800, 820, 810],
            ibiStatus: [0, 0, 0],
          ),
          _sample(
            heartRate: 100,
            heartRateStatus: 0,
            ibi: [900, 930, 910],
            ibiStatus: [0, 0, 0],
          ),
          _sample(
            heartRate: 80,
            heartRateStatus: 1,
            ibi: [750, 770, 760],
            ibiStatus: [0, 0, 0],
          ),
        ],
      );

      expect(measurement.heartRateSamples, [70, 80]);
      expect(measurement.averageHeartRateBpm, 75);
      expect(measurement.latestHeartRateBpm, 80);
      expect(measurement.hasValidHeartRate, isTrue);
      expect(measurement.rawIbiMs, [
        800,
        820,
        810,
        900,
        930,
        910,
        750,
        770,
        760,
      ]);
      expect(measurement.validIbiMs, measurement.rawIbiMs);
      expect(measurement.prvRmssdMs, closeTo(19.5789, 0.00001));
    });

    test('returns null summaries when packets are invalid or absent', () {
      final measurement = SensorMeasurement(
        metric: SamsungMetric.heartRate,
        samples: [
          _sample(
            heartRate: 0,
            heartRateStatus: 0,
            ibi: [800, 820],
            ibiStatus: [1, 1],
          ),
        ],
      );

      expect(measurement.hasValidHeartRate, isFalse);
      expect(measurement.averageHeartRateBpm, isNull);
      expect(measurement.latestHeartRateBpm, isNull);
      expect(measurement.validIbiMs, isEmpty);
      expect(measurement.prvRmssdMs, isNull);
    });
  });

  test('decodes capability and unavailable event for a watch without BIA', () {
    final capability = MetricCapability.fromMap({
      'metric': 'bia',
      'supported': false,
      'reason': 'BIA_ON_DEMAND is not reported by this watch.',
    });
    final event = SamsungSensorEvent.fromMap({
      'type': 'unavailable',
      'metric': 'bia',
      'reason': 'BIA_ON_DEMAND is not reported by this watch.',
    });

    expect(capability.metric, SamsungMetric.bia);
    expect(capability.isSupported, isFalse);
    expect(event, isA<MetricUnavailable>());
    expect((event as MetricUnavailable).reason, contains('not reported'));
  });

  test('exposes raw PPG channels and typed BIA measurements', () {
    final ppg = MetricSample.fromMap({
      'type': 'sample',
      'metric': 'ppg',
      'sensorTimestampMs': 900,
      'receivedAtMs': 1700000000000,
      'raw': {
        'PPG_GREEN': [10, 20, 30],
        'PPG_IR': [40, 50],
        'PPG_RED': [60],
      },
    });
    final bia = MetricSample.fromMap({
      'type': 'sample',
      'metric': 'bia',
      'sensorTimestampMs': 901,
      'receivedAtMs': 1700000000001,
      'raw': {
        'BODY_FAT_RATIO': 21.4,
        'BODY_FAT_MASS': 14.2,
        'SKELETAL_MUSCLE_MASS': 26.1,
        'TOTAL_BODY_WATER': 32.8,
      },
    });

    expect(ppg.ppgGreen, [10, 20, 30]);
    expect(ppg.ppgInfrared, [40, 50]);
    expect(ppg.ppgRed, [60]);
    expect(bia.bodyFatPercent, 21.4);
    expect(bia.bodyFatMassKg, 14.2);
    expect(bia.skeletalMuscleMassKg, 26.1);
    expect(bia.totalBodyWaterKg, 32.8);
    expect(bia.value('BODY_FAT_RATIO'), 21.4);
  });
}

MetricSample _sample({
  required num heartRate,
  required num heartRateStatus,
  required List<num> ibi,
  required List<num> ibiStatus,
}) => MetricSample(
  metric: SamsungMetric.heartRate,
  sensorTimestampMs: 1,
  receivedAt: DateTime.utc(2026),
  raw: {
    'HEART_RATE': heartRate,
    'HEART_RATE_STATUS': heartRateStatus,
    'IBI_LIST': ibi,
    'IBI_STATUS_LIST': ibiStatus,
  },
);
