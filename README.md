# Samsung Watch Metrics for Flutter on Wear OS

`samsung_watch_metrics` lets a Flutter app running **on a Samsung Galaxy Watch** stream raw photoplethysmography (PPG), heart rate in BPM and inter-beat intervals (IBI). The plugin wraps the Samsung Health Sensor SDK so you can check tracker support, start measurements and read samples in Dart without writing Kotlin.

Use it for live measurements on a physical Galaxy Watch4 or later running Wear OS powered by Samsung. For a phone app that needs saved Samsung Health records, use a health data API instead. This plugin does not read history, transfer readings to a phone or support other Wear OS brands.

**Validation status for 0.1.0** — Dart tests cover packet parsing, summaries and mocked channel calls. An Android debug app compiled with the local SDK. Live readings on physical watches remain unverified. [BIA and MF-BIA have a known limitation](#can-i-measure-body-composition-with-bia).

## Which tracker should I use?

| Data you need | Dart tracker | What to read |
| --- | --- | --- |
| Heart rate and beat timing | `SamsungMetric.heartRate` | `heartRateBpm`, `hasValidHeartRate`, `ibiMs`, `ibiStatus`, `validIbiMs` |
| Raw optical waveform | `SamsungMetric.ppg` | `ppgGreen`, `ppgInfrared`, `ppgRed` and channel status fields in `raw` |
| Skin temperature, electrodermal activity or motion | `skinTemperature`, `eda`, `accelerometer` on `SamsungMetric` | SDK values and status fields in `raw` |
| On-demand ECG or blood oxygen (SpO₂) | `SamsungMetric.ecg`, `SamsungMetric.spo2` | SDK packets in `raw` during a short measurement |

The watch's Health Sensor Service determines which trackers it advertises. Follow [Samsung's tracker instructions](https://developer.samsung.com/health/sensor/api-reference/com/samsung/android/service/health/tracking/data/HealthTrackerType.html) for contact requirements and time limits. Stop on-demand trackers within 30 seconds.

## Install in a Flutter watch app

1. Use Flutter 3.32 or later, Dart 3.8.1 or later within Dart 3, Android SDK 36, Java 17 and an app `minSdk` of at least 30.
2. For a local checkout, add the plugin under `dependencies` in the watch app's `pubspec.yaml`. Adjust the path to the directory containing this README and run `flutter pub get`.

   ```yaml
   dependencies:
     samsung_watch_metrics:
       path: ../WearOS
   ```

3. Download the [Samsung Health Sensor SDK](https://developer.samsung.com/health/sensor/overview.html) separately. The plugin targets SDK 1.4.1. Review the [SDK license](https://developer.samsung.com/health/sensor/sdk-license-partner-service-agreement.html) and place `samsung-health-sensor-api.aar` in the watch app's `android/app/libs/`. Keep it out of source control.
4. Add the library to the watch app's `android/app/build.gradle.kts`. The plugin uses `compileOnly` and ships without the AAR.

   ```kotlin
   dependencies {
       implementation(files("libs/samsung-health-sensor-api.aar"))
   }
   ```

5. Rebuild on a physical watch. The plugin declares sensor permissions and requests the relevant [runtime permission](https://developer.samsung.com/health/sensor/guide/permission-request.html) when you start a tracker. Samsung provides developer mode for testing and requires partner approval with the app ID and signing certificate for distribution. See [Samsung's app creation process](https://developer.samsung.com/health/sensor/process.html).

## How do I stream raw PPG in Flutter?

Call this function from a foreground watch screen after Flutter has initialized. It requests green, infrared and red together. The callback receives each packet as it arrives. Keep the screen active during the example and handle connection or permission exceptions in the calling UI.

```dart
import 'package:samsung_watch_metrics/samsung_watch_metrics.dart';

Future<void> readPpg({
  required void Function(MetricSample) onSample,
  required void Function(MetricUnavailable) onUnavailable,
  required void Function(SensorError) onError,
}) async {
  final sensor = SamsungWatchMetrics();
  const metric = SamsungMetric.ppg;
  final subscription = sensor.events.listen((event) {
    switch (event) {
      case MetricSample sample when sample.metric == metric:
        onSample(sample);
      case MetricUnavailable failure:
        onUnavailable(failure);
      case SensorError error:
        onError(error);
      default:
        break;
    }
  });

  try {
    await sensor.connect();
    if (!await sensor.start(metric)) return;
    await Future<void>.delayed(const Duration(seconds: 10));
    await sensor.stop(metric);
  } finally {
    try {
      await sensor.disconnect();
    } finally {
      await subscription.cancel();
    }
  }
}
```

In `onSample`, use `sample.ppgGreen` for a list of green values and `sample.value('GREEN_STATUS')` for the corresponding SDK status. A single numeric channel value becomes a one-element list. An absent channel gives an empty list. `sample.raw` preserves the original SDK field names and values. Keep `sensorTimestampMs` separate from `receivedAt`, the wall-clock time recorded by the plugin.

## How do I disable unavailable metrics?

After `await sensor.connect()`, use the advertised tracker set to enable controls in the watch UI.

```dart
final capabilities = await sensor.getCapabilities();
final supported = {
  for (final item in capabilities)
    if (item.isSupported) item.metric,
};
final enablePpgButton = supported.contains(SamsungMetric.ppg);
```

Subscribe before calling `start()`. Use one `SamsungWatchMetrics` instance for the session. Cancelling the last event subscription disconnects all its trackers.

| What happens | How to handle it |
| --- | --- |
| The watch does not advertise the tracker | `start()` returns `false`. Read `MetricUnavailable.reason` through `events` or `unavailableMetrics.listen(...)`. |
| Android denies access | Handle the failed start call and check the `permission_denied` error. Keep this separate from hardware support. |
| Samsung reports `SDK_POLICY_ERROR` | Check Samsung authorization for the app ID and signing certificate. |
| The tracker starts but returns poor contact or missing fields | Inspect the packet's status values before displaying a result. A successful start only confirms listener registration. |

## Can I calculate HRV from Galaxy Watch data?

This plugin calculates **pulse rate variability (PRV)** from optical pulse intervals. It does not calculate ECG-derived heart rate variability (HRV). Choose `SamsungMetric.heartRate` for Samsung's IBI values. You do not need to detect peaks in the raw PPG waveform.

Collect heart-rate packets during a single session, then pass them to this function.

```dart
SensorMeasurement summarizeHeartRate(List<MetricSample> packets) {
  return SensorMeasurement(
    metric: SamsungMetric.heartRate,
    samples: packets,
  );
}
```

- `averageHeartRateBpm` and `latestHeartRateBpm` use positive BPM readings with Samsung status 1.
- `rawIbiMs` includes all supplied intervals. `validIbiMs` keeps positive intervals paired with status 0.
- `prvRmssdMs` uses adjacent valid intervals within each packet. It never bridges invalid readings or packet boundaries. It returns `null` when fewer than two valid differences are available, even if the watch reports BPM.

## Can I measure body composition with BIA?

Version 0.1.0 can report whether the watch advertises BIA or multi-frequency BIA. **Live BIA measurement is incomplete.** [Samsung requires a user profile](https://developer.samsung.com/health/sensor/api-reference/com/samsung/android/service/health/tracking/HealthTrackingService.html) for both trackers. The current `start()` API cannot supply that profile. Keep those measurement buttons disabled even if the watch advertises them.

The Dart getters parse supplied BIA packets. Samsung specifies [total body water in liters](https://developer.samsung.com/health/sensor/api-reference/com/samsung/android/service/health/tracking/data/ValueKey.BiaSet.html). Use `sample.value('TOTAL_BODY_WATER')` in liters. The current `totalBodyWaterKg` getter returns the same number without conversion and its unit suffix is incorrect.
