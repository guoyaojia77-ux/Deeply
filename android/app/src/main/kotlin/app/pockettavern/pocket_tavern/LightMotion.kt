package app.pockettavern.pocket_tavern

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.PowerManager
import android.view.Surface
import android.view.WindowManager
import io.flutter.plugin.common.EventChannel

internal class LightMotion(private val context: Context) : EventChannel.StreamHandler, SensorEventListener {
    private val sensors = context.getSystemService(SensorManager::class.java)
    private val power = context.getSystemService(PowerManager::class.java)
    private val window = context.getSystemService(WindowManager::class.java)
    private var sink: EventChannel.EventSink? = null
    private var lastSample = 0L
    private val battery = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = syncPower()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (sink != null) stop()
        sink = events
        val filter = IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(battery, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(battery, filter)
        }
        syncPower()
    }

    private fun syncPower() {
        val events = sink ?: return
        sensors.unregisterListener(this)
        val saving = power.isPowerSaveMode
        events.success(saving)
        if (!saving) {
            val accelerometer = sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
            lastSample = 0L
            sensors.registerListener(this, accelerometer, 33_333)
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        // 部分设备会以高于请求的频率回调，限制通道和绘制的更新频率。
        if (event.timestamp - lastSample < 33_000_000L) return
        lastSample = event.timestamp
        @Suppress("DEPRECATION")
        val horizontal = when (window.defaultDisplay.rotation) {
            Surface.ROTATION_90 -> event.values[1]
            Surface.ROTATION_180 -> -event.values[0]
            Surface.ROTATION_270 -> -event.values[1]
            else -> event.values[0]
        }
        sink?.success((horizontal / SensorManager.GRAVITY_EARTH).toDouble().coerceIn(-1.0, 1.0))
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun onCancel(arguments: Any?) = stop()

    fun stop() {
        if (sink == null) return
        sink = null
        sensors.unregisterListener(this)
        context.unregisterReceiver(battery)
    }
}
