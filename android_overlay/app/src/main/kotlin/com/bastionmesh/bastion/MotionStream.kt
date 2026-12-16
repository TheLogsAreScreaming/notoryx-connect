package com.bastionmesh.bastion

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorManager
import android.hardware.TriggerEvent
import android.hardware.TriggerEventListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/**
 * Wakes the resting phone GPS (bastion_phone_position.dart) when the phone
 * starts moving, from the significant-motion sensor: a one-shot, hardware
 * low-power trigger that fires once a walk or drive starts and costs almost
 * nothing while the phone is still. Re-armed after each trigger while
 * Flutter listens, and never armed otherwise. Sends `true` per trigger.
 * After Meshtastic-Android #8144 (GPL-3.0; see THIRD_PARTY_NOTICES.md).
 */
class MotionStream(context: Context) : EventChannel.StreamHandler {
    private val sensors = context.applicationContext.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val motion: Sensor? = sensors.getDefaultSensor(Sensor.TYPE_SIGNIFICANT_MOTION)
    private var sink: EventChannel.EventSink? = null

    private val listener = object : TriggerEventListener() {
        override fun onTrigger(event: TriggerEvent?) {
            val events = sink ?: return
            events.success(true)
            // The sensor disarms itself after firing.
            motion?.let { sensors.requestTriggerSensor(this, it) }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val sensor = motion
        if (sensor == null) {
            events.error("no_sensor", "This phone has no significant-motion sensor", null)
            return
        }
        sink = events
        sensors.requestTriggerSensor(listener, sensor)
    }

    override fun onCancel(arguments: Any?) {
        motion?.let { sensors.cancelTriggerSensor(listener, it) }
        sink = null
    }

    companion object {
        const val EVENTS = "notoryx/significant_motion"

        /** Connects the motion channel to an engine. */
        fun attach(context: Context, messenger: BinaryMessenger) {
            EventChannel(messenger, EVENTS).setStreamHandler(MotionStream(context))
        }
    }
}
