package dev.nme.samsung_watch_metrics

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.samsung.android.service.health.tracking.ConnectionListener
import com.samsung.android.service.health.tracking.HealthTracker
import com.samsung.android.service.health.tracking.HealthTrackerException
import com.samsung.android.service.health.tracking.HealthTrackingService
import com.samsung.android.service.health.tracking.data.DataPoint
import com.samsung.android.service.health.tracking.data.HealthTrackerType
import com.samsung.android.service.health.tracking.data.PpgType
import com.samsung.android.service.health.tracking.data.ValueKey
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.lang.reflect.Modifier

/** Samsung Health Sensor SDK adapter. The SDK AAR is supplied by the host app. */
class SamsungWatchMetricsPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var context: Context? = null
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var methods: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var service: HealthTrackingService? = null
    private var connected = false
    private var connectionTimeout: Runnable? = null
    private var pendingConnect: MethodChannel.Result? = null
    private var pendingStart: MethodChannel.Result? = null
    private var pendingMetric: SamsungMetric? = null
    private val activeTrackers = mutableMapOf<SamsungMetric, HealthTracker>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        disconnectInternal()
        methods?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        methods = null
        eventChannel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "connect" -> connect(result)
                "getCapabilities" -> result.success(getCapabilities())
                "startMetric" -> startMetric(parseMetric(call), result)
                "stopMetric" -> {
                    val metric = parseMetric(call)
                    stopMetric(metric)
                    result.success(null)
                }
                "disconnect" -> {
                    disconnectInternal()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            val code = errorCode(error)
            val message = error.message ?: "Samsung sensor operation failed."
            emit(mapOf("type" to "error", "code" to code, "message" to message))
            result.error(code, message, null)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
        emit(mapOf("type" to "status", "status" to if (connected) "connected" else "disconnected"))
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        disconnectInternal()
    }

    private fun connect(result: MethodChannel.Result) {
        if (connected) {
            result.success(null)
            return
        }
        val appContext = context ?: error("Flutter engine is detached.")
        val attachedActivity = activity
        if (attachedActivity == null) {
            result.error("activity_unavailable", "Connect from the foreground watch app.", null)
            return
        }
        if (!appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_WATCH) ||
            !Build.MANUFACTURER.equals("samsung", ignoreCase = true)
        ) {
            result.error(
                "device_unsupported",
                "Samsung Health Sensor SDK requires a supported Samsung Galaxy Watch.",
                null,
            )
            return
        }
        if (pendingConnect != null) {
            result.error("connection_in_progress", "Health Sensor Service is connecting.", null)
            return
        }
        pendingConnect = result
        emit(mapOf("type" to "status", "status" to "connecting"))
        try {
            val listener = object : ConnectionListener {
                override fun onConnectionSuccess() {
                    mainHandler.post {
                        cancelConnectionTimeout()
                        connected = true
                        emit(mapOf("type" to "status", "status" to "connected"))
                        pendingConnect?.success(null)
                        pendingConnect = null
                    }
                }

                override fun onConnectionEnded() {
                    mainHandler.post {
                        cancelConnectionTimeout()
                        val wasMeasuring = activeTrackers.isNotEmpty()
                        activeTrackers.clear()
                        connected = false
                        emit(mapOf("type" to "status", "status" to "disconnected"))
                        if (wasMeasuring) {
                            emit(mapOf(
                                "type" to "error",
                                "code" to "measurement_interrupted",
                                "message" to "Samsung Health Sensor Service disconnected during measurement.",
                            ))
                        }
                        pendingConnect?.error("connection_ended", "Health Sensor Service disconnected.", null)
                        pendingConnect = null
                        service = null
                    }
                }

                override fun onConnectionFailed(exception: HealthTrackerException) {
                    mainHandler.post {
                        cancelConnectionTimeout()
                        connected = false
                        service = null
                        pendingConnect?.error(
                            "connection_failed",
                            "Could not connect to Samsung Health Sensor Service (${exception.errorCode}).",
                            null,
                        )
                        pendingConnect = null
                        emit(mapOf(
                            "type" to "error",
                            "code" to "connection_failed",
                            "message" to "Could not connect to Samsung Health Sensor Service (${exception.errorCode}).",
                        ))
                    }
                }
            }
            service = HealthTrackingService(listener, appContext)
            connectionTimeout = Runnable {
                if (!connected && pendingConnect != null) {
                    pendingConnect?.error(
                        "connection_timeout",
                        "Samsung Health Sensor Service did not respond. Check that it is installed and updated.",
                        null,
                    )
                    pendingConnect = null
                    try {
                        service?.disconnectService()
                    } catch (_: Throwable) {
                        // Timeout cleanup is best-effort.
                    }
                    service = null
                    emit(mapOf(
                        "type" to "error",
                        "code" to "connection_timeout",
                        "message" to "Samsung Health Sensor Service did not respond.",
                    ))
                }
            }.also { mainHandler.postDelayed(it, CONNECTION_TIMEOUT_MS) }
            service!!.connectService()
        } catch (error: Throwable) {
            cancelConnectionTimeout()
            pendingConnect = null
            service = null
            throw error
        }
    }

    private fun getCapabilities(): List<Map<String, Any?>> {
        val activeService = service
        if (!connected || activeService == null) error("Connect to Health Sensor Service first.")
        val supported = activeService.trackingCapability.supportHealthTrackerTypes
        return SamsungMetric.values().map { metric ->
            val availableOnWatch = supported.contains(metric.trackerType)
            val limitation = implementationLimitation(metric)
            val isSupported = availableOnWatch && limitation == null
            mapOf(
                "metric" to metric.wireName,
                "supported" to isSupported,
                "reason" to when {
                    isSupported -> null
                    !availableOnWatch -> "${metric.trackerType} is not reported by this watch's Health Sensor Service."
                    else -> limitation
                },
            )
        }
    }

    private fun startMetric(metric: SamsungMetric, result: MethodChannel.Result) {
        if (!connected || service == null) error("Connect to Health Sensor Service first.")
        if (eventSink == null) error("Listen to events before starting a metric.")
        if (activeTrackers.containsKey(metric)) {
            result.success(true)
            return
        }
        if (pendingStart != null) {
            result.error("permission_request_in_progress", "Another sensor permission request is active.", null)
            return
        }
        implementationLimitation(metric)?.let { reason ->
            emit(mapOf("type" to "unavailable", "metric" to metric.wireName, "reason" to reason))
            result.success(false)
            return
        }
        val supported = service!!.trackingCapability.supportHealthTrackerTypes.contains(metric.trackerType)
        if (!supported) {
            val reason = "${metric.trackerType} is not reported by this watch's Health Sensor Service."
            emit(mapOf("type" to "unavailable", "metric" to metric.wireName, "reason" to reason))
            result.success(false)
            return
        }
        val requestedPermissions = permissionsFor(metric).distinct()
        val attachedActivity = activity ?: error("A foreground watch activity is required to request sensor permission.")
        val missing = requestedPermissions.filter {
            attachedActivity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(startTracker(metric))
            return
        }
        if (activityBinding == null) error("The Flutter activity is not attached.")
        pendingStart = result
        pendingMetric = metric
        attachedActivity.requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != PERMISSION_REQUEST_CODE) return false
        val metric = pendingMetric
        val result = pendingStart
        pendingMetric = null
        pendingStart = null
        if (metric == null || result == null) return true
        if (grantResults.isEmpty() || grantResults.any { it != PackageManager.PERMISSION_GRANTED }) {
            val message = "Required sensor permission was denied."
            emit(mapOf(
                "type" to "error", "metric" to metric.wireName,
                "code" to "permission_denied", "message" to message,
            ))
            result.error("permission_denied", message, null)
            return true
        }
        try {
            result.success(startTracker(metric))
        } catch (error: Throwable) {
            val message = error.message ?: "Could not start sensor tracker."
            emit(mapOf(
                "type" to "error", "metric" to metric.wireName,
                "code" to errorCode(error), "message" to message,
            ))
            result.error(errorCode(error), message, null)
        }
        return true
    }

    private fun startTracker(metric: SamsungMetric): Boolean {
        val activeService = service ?: error("Health Sensor Service is disconnected.")
        if (!activeService.trackingCapability.supportHealthTrackerTypes.contains(metric.trackerType)) {
            emit(mapOf(
                "type" to "unavailable", "metric" to metric.wireName,
                "reason" to "${metric.trackerType} is not available on this watch.",
            ))
            return false
        }
        val listener = object : HealthTracker.TrackerEventListener {
            override fun onDataReceived(dataPoints: List<DataPoint>) {
                val packets = try {
                    dataPoints.map { point -> sampleEvent(metric, point) }
                } catch (error: Throwable) {
                    listOf(mapOf(
                        "type" to "error", "metric" to metric.wireName,
                        "code" to "decode_failed",
                        "message" to (error.message ?: "Could not decode Samsung sensor packet."),
                    ))
                }
                mainHandler.post {
                    if (activeTrackers.containsKey(metric)) packets.forEach(::emit)
                }
            }

            override fun onError(error: HealthTracker.TrackerError) {
                mainHandler.post {
                    emit(mapOf(
                        "type" to "error", "metric" to metric.wireName,
                        "code" to error.name,
                        "message" to trackerErrorMessage(error),
                    ))
                    stopMetric(metric)
                }
            }

            override fun onFlushCompleted() = Unit
        }
        val tracker = if (metric == SamsungMetric.PPG) {
            activeService.getHealthTracker(
                metric.trackerType,
                setOf(PpgType.GREEN, PpgType.IR, PpgType.RED),
            )
        } else {
            activeService.getHealthTracker(metric.trackerType)
        }
        activeTrackers[metric] = tracker
        try {
            tracker.setEventListener(listener)
            emit(mapOf("type" to "status", "metric" to metric.wireName, "status" to "measuring"))
            return true
        } catch (error: Throwable) {
            activeTrackers.remove(metric)
            tracker.unsetEventListener()
            throw error
        }
    }

    private fun sampleEvent(metric: SamsungMetric, point: DataPoint): Map<String, Any?> {
        val group = valueSetClass(metric)
        val raw = linkedMapOf<String, Any?>()
        for (field in group.fields) {
            if (!Modifier.isStatic(field.modifiers) || field.name == "Companion") continue
            val key = field.get(null) as? ValueKey<*> ?: continue
            val value = readValue(point, key) ?: continue
            raw[field.name] = normalize(value)
        }
        return mapOf(
            "type" to "sample",
            "metric" to metric.wireName,
            "sensorTimestampMs" to point.timestamp,
            "receivedAtMs" to System.currentTimeMillis(),
            "raw" to raw,
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun readValue(point: DataPoint, key: ValueKey<*>): Any? =
        point.getValue(key as ValueKey<Any>)

    private fun valueSetClass(metric: SamsungMetric): Class<*> {
        val nestedName = when (metric) {
            SamsungMetric.HEART_RATE -> "HeartRateSet"
            SamsungMetric.PPG -> "PpgSet"
            SamsungMetric.BIA -> "BiaSet"
            SamsungMetric.ECG -> "EcgSet"
            SamsungMetric.EDA -> "EdaSet"
            SamsungMetric.MULTI_FREQUENCY_BIA -> "MfBiaSet"
            SamsungMetric.SKIN_TEMPERATURE -> "SkinTemperatureSet"
            SamsungMetric.SPO2 -> "Spo2Set"
            SamsungMetric.ACCELEROMETER -> "AccelerometerSet"
        }
        return Class.forName("com.samsung.android.service.health.tracking.data.ValueKey\$$nestedName")
    }

    private fun normalize(value: Any): Any = when (value) {
        is Number, is Boolean, is String -> value
        is Iterable<*> -> value.mapNotNull { item -> item?.let(::normalize) }
        is IntArray -> value.toList()
        is LongArray -> value.toList()
        is FloatArray -> value.toList()
        is DoubleArray -> value.toList()
        is BooleanArray -> value.toList()
        else -> value.toString()
    }

    private fun permissionsFor(metric: SamsungMetric): List<String> {
        if (Build.VERSION.SDK_INT >= 36) {
            return when (metric) {
                SamsungMetric.HEART_RATE -> listOf("android.permission.health.READ_HEART_RATE")
                SamsungMetric.SPO2 -> listOf("android.permission.health.READ_OXYGEN_SATURATION")
                SamsungMetric.SKIN_TEMPERATURE -> listOf("android.permission.health.READ_SKIN_TEMPERATURE")
                SamsungMetric.ACCELEROMETER -> listOf(Manifest.permission.ACTIVITY_RECOGNITION)
                else -> listOf("com.samsung.android.hardware.sensormanager.permission.READ_ADDITIONAL_HEALTH_DATA")
            }
        }
        return when (metric) {
            SamsungMetric.ACCELEROMETER -> listOf(Manifest.permission.ACTIVITY_RECOGNITION)
            else -> listOf(Manifest.permission.BODY_SENSORS)
        }
    }

    private fun implementationLimitation(metric: SamsungMetric): String? = when (metric) {
        SamsungMetric.BIA, SamsungMetric.MULTI_FREQUENCY_BIA ->
            "Samsung requires a TrackerUserProfile for this measurement. Profile input is not available in this plugin version."
        else -> null
    }

    private fun stopMetric(metric: SamsungMetric) {
        activeTrackers.remove(metric)?.let { tracker ->
            try {
                tracker.unsetEventListener()
            } catch (_: Throwable) {
                // Disconnect below is the fallback cleanup path.
            }
        }
        emit(mapOf("type" to "status", "metric" to metric.wireName, "status" to "stopped"))
    }

    private fun disconnectInternal() {
        cancelConnectionTimeout()
        pendingStart?.error("disconnected", "Sensor start was cancelled because the connection closed.", null)
        pendingStart = null
        pendingMetric = null
        activeTrackers.keys.toList().forEach(::stopMetric)
        try {
            service?.disconnectService()
        } catch (_: Throwable) {
            // Closing the connection is best-effort during teardown.
        }
        service = null
        connected = false
        pendingConnect?.error("disconnected", "Health Sensor Service was disconnected.", null)
        pendingConnect = null
        emit(mapOf("type" to "status", "status" to "disconnected"))
    }

    private fun parseMetric(call: MethodCall): SamsungMetric {
        val arguments = call.arguments as? Map<*, *> ?: error("Metric argument is required.")
        val wireName = arguments["metric"] as? String ?: error("Metric argument is required.")
        return SamsungMetric.values().firstOrNull { it.wireName == wireName }
            ?: error("Unknown Samsung metric '$wireName'.")
    }

    private fun emit(event: Map<String, Any?>) {
        mainHandler.post { eventSink?.success(event) }
    }

    private fun cancelConnectionTimeout() {
        connectionTimeout?.let(mainHandler::removeCallbacks)
        connectionTimeout = null
    }

    private fun errorCode(error: Throwable): String = when (error) {
        is SecurityException -> "permission_denied"
        is HealthTrackerException -> "health_sensor_service_error"
        is LinkageError -> "sdk_version_mismatch"
        else -> "sensor_error"
    }

    private fun trackerErrorMessage(error: HealthTracker.TrackerError): String = when (error) {
        HealthTracker.TrackerError.SDK_POLICY_ERROR ->
            "Samsung developer mode or partner authorization may be required."
        HealthTracker.TrackerError.PERMISSION_ERROR -> "Samsung denied the requested sensor permission."
        else -> "Samsung sensor tracker reported ${error.name}."
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)
    override fun onDetachedFromActivity() = detachActivity()

    private fun detachActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    private enum class SamsungMetric(val wireName: String, val trackerType: HealthTrackerType) {
        HEART_RATE("heartRate", HealthTrackerType.HEART_RATE_CONTINUOUS),
        PPG("ppg", HealthTrackerType.PPG_CONTINUOUS),
        BIA("bia", HealthTrackerType.BIA_ON_DEMAND),
        ECG("ecg", HealthTrackerType.ECG_ON_DEMAND),
        EDA("eda", HealthTrackerType.EDA_CONTINUOUS),
        MULTI_FREQUENCY_BIA("multiFrequencyBia", HealthTrackerType.MF_BIA_ON_DEMAND),
        SKIN_TEMPERATURE("skinTemperature", HealthTrackerType.SKIN_TEMPERATURE_CONTINUOUS),
        SPO2("spo2", HealthTrackerType.SPO2_ON_DEMAND),
        ACCELEROMETER("accelerometer", HealthTrackerType.ACCELEROMETER_CONTINUOUS),
    }

    companion object {
        private const val METHOD_CHANNEL = "dev.nme.samsung_watch_metrics/methods"
        private const val EVENT_CHANNEL = "dev.nme.samsung_watch_metrics/events"
        private const val PERMISSION_REQUEST_CODE = 4781
        private const val CONNECTION_TIMEOUT_MS = 20_000L
    }
}

