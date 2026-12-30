## 0.1.1

- Add the repository URL to package metadata so pub.dev can verify the source repository.

## 0.1.0

- Uses `samsung_watch_metrics` with `SamsungWatchMetrics` as the Dart entry point.
- Initial Android plugin API for capability checks and Samsung Health Sensor SDK metrics.
- Exposes raw samples plus typed heart-rate, IBI, PPG, and BIA accessors.
- Reports unsupported metrics as stream events instead of silently fabricating data.

