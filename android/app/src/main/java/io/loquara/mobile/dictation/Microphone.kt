package io.loquara.mobile.dictation

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.MediaRecorder
import android.os.Build
import androidx.annotation.RequiresApi
import io.loquara.mobile.settings.MicrophoneChoice

/** Throws [IllegalStateException] when the microphone cannot be opened. */
class Microphone(context: Context, choice: MicrophoneChoice) : AudioSource {
    private val audio = context.getSystemService(AudioManager::class.java)
    private var usesWireless = false

    @Volatile
    override var isSilenced = false
        private set
    private val record = open(choice)

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) followSilence()
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun followSilence() = record.registerAudioRecordingCallback(
        Runnable::run,
        object : AudioManager.AudioRecordingCallback() {
            override fun onRecordingConfigChanged(configs: List<AudioRecordingConfiguration>) {
                val own = configs.find { it.clientAudioSessionId == record.audioSessionId } ?: return
                isSilenced = own.isClientSilenced
            }
        }
    )

    // The service checks the permission before it gets here.
    @SuppressLint("MissingPermission")
    private fun open(choice: MicrophoneChoice): AudioRecord {
        val minBytes = AudioRecord.getMinBufferSize(
            Dictation.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val opened = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            Dictation.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            // Two seconds, in case the phone is busy with something else.
            minBytes.coerceAtLeast(2 * 2 * Dictation.SAMPLE_RATE)
        )
        try {
            // Android falls back to another microphone when this one goes away.
            device(choice)?.let {
                opened.preferredDevice = it
                if (it.type in WIRELESS) openWirelessLine()
            }
            opened.startRecording()
            check(opened.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "The microphone did not start" }
        } catch (e: IllegalStateException) {
            opened.release()
            closeWirelessLine()
            throw e
        }
        return opened
    }

    /** Null leaves it to Android, which takes the phone or a headset with a cable. */
    private fun device(choice: MicrophoneChoice): AudioDeviceInfo? {
        val wanted = when (choice) {
            MicrophoneChoice.Automatic -> return null
            MicrophoneChoice.Phone -> listOf(AudioDeviceInfo.TYPE_BUILTIN_MIC)
            MicrophoneChoice.Headset -> WIRED + WIRELESS
        }
        val devices = audio.getDevices(AudioManager.GET_DEVICES_INPUTS)
        return wanted.firstNotNullOfOrNull { type -> devices.find { it.type == type } }
    }

    /** Bluetooth headsets record only while a line like that of a call is open. */
    private fun openWirelessLine() {
        usesWireless = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            audio.availableCommunicationDevices.find { it.type in WIRELESS }?.let(audio::setCommunicationDevice)
        } else {
            @Suppress("DEPRECATION")
            audio.startBluetoothSco()
        }
    }

    private fun closeWirelessLine() {
        if (!usesWireless) return
        usesWireless = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            audio.clearCommunicationDevice()
        } else {
            @Suppress("DEPRECATION")
            audio.stopBluetoothSco()
        }
    }

    override fun read(buffer: ShortArray): Int = record.read(buffer, 0, buffer.size)

    override fun close() {
        runCatching { record.stop() }
        record.release()
        closeWirelessLine()
    }

    private companion object {
        val WIRED = listOf(AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_USB_HEADSET)
        val WIRELESS = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            listOf(AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLUETOOTH_SCO)
        } else {
            listOf(AudioDeviceInfo.TYPE_BLUETOOTH_SCO)
        }
    }
}
