package com.minimed.bridge.minimed_pixel_bridge

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.Geocoder
import android.location.Location
import android.location.LocationManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.content.ContextCompat
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.PI
import kotlin.math.sin

/**
 * Native Android helper for severe hypoglycemia emergency escalation:
 * 1. Maximum-volume alarm-stream siren + strong vibration (bypasses silent mode)
 * 2. European Portuguese (pt-PT) TextToSpeech readout on maximum loudspeaker volume
 * 3. Fast GPS + reverse-geocoded address lookup for SMS & 112 operator readout
 */
object EmergencyAudioHelper {
    private val sirenRunning = AtomicBoolean(false)
    private var sirenThread: Thread? = null
    private var previousAlarmVolume: Int? = null
    private var ttsEngine: TextToSpeech? = null
    private var ttsReady = false
    private var pendingSpeechText: String? = null

    fun hasLocationPermission(context: Context): Boolean {
        val fine = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        return fine || coarse
    }

    fun getBestLastLocation(context: Context): Map<String, Any?>? {
        if (!hasLocationPermission(context)) return null
        return try {
            val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
                ?: return null
            val providers = listOf(
                LocationManager.GPS_PROVIDER,
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER
            )
            var best: Location? = null
            for (provider in providers) {
                try {
                    @Suppress("MissingPermission")
                    val loc = lm.getLastKnownLocation(provider)
                    if (loc != null) {
                        if (best == null ||
                            loc.time > best.time - 120_000L && loc.accuracy < best.accuracy ||
                            loc.time > best.time + 300_000L
                        ) {
                            best = loc
                        }
                    }
                } catch (_: Exception) {
                }
            }
            val found = best ?: return null
            val lat = found.latitude
            val lon = found.longitude
            val mapsUrl = String.format(Locale.US, "https://maps.google.com/?q=%.6f,%.6f", lat, lon)
            var addressText: String? = null
            try {
                if (Geocoder.isPresent()) {
                    val geocoder = Geocoder(context, Locale("pt", "PT"))
                    @Suppress("DEPRECATION")
                    val list = geocoder.getFromLocation(lat, lon, 1)
                    if (!list.isNullOrEmpty()) {
                        val addr = list[0]
                        val parts = listOfNotNull(
                            addr.thoroughfare,
                            addr.subThoroughfare,
                            addr.locality ?: addr.subAdminArea,
                            addr.postalCode
                        ).filter { it.isNotBlank() }
                        if (parts.isNotEmpty()) {
                            addressText = parts.joinToString(", ")
                        } else if (!addr.getAddressLine(0).isNullOrBlank()) {
                            addressText = addr.getAddressLine(0)
                        }
                    }
                }
            } catch (_: Exception) {
            }

            mapOf(
                "latitude" to lat,
                "longitude" to lon,
                "accuracyMeters" to found.accuracy.toDouble(),
                "address" to addressText,
                "mapsUrl" to mapsUrl
            )
        } catch (_: Exception) {
            null
        }
    }

    fun startMaxVolumeSiren(context: Context, durationSeconds: Int = 15) {
        stopSiren(context)
        val clampedSec = durationSeconds.coerceIn(3, 60)
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (audioManager != null) {
            try {
                if (previousAlarmVolume == null) {
                    previousAlarmVolume = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
                }
                val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, maxVol, 0)
            } catch (_: Exception) {
            }
        }

        startEmergencyVibration(context)
        sirenRunning.set(true)

        sirenThread = Thread {
            val sampleRate = 22050
            val chunkSamples = (sampleRate * 0.25).toInt() // 250ms per tone step
            val buffer = ShortArray(chunkSamples)
            var track: AudioTrack? = null
            try {
                val minBuf = AudioTrack.getMinBufferSize(
                    sampleRate,
                    AudioFormat.CHANNEL_OUT_MONO,
                    AudioFormat.ENCODING_PCM_16BIT
                ).coerceAtLeast(chunkSamples * 2)

                track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ALARM)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sampleRate)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(minBuf)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()

                track.play()

                val totalChunks = clampedSec * 4
                var phase = 0.0
                for (step in 0 until totalChunks) {
                    if (!sirenRunning.get()) break
                    // Piercing dual-tone European emergency siren (880 Hz <-> 1380 Hz)
                    val freq = if (step % 2 == 0) 960.0 else 1420.0
                    val phaseInc = 2.0 * PI * freq / sampleRate
                    for (i in 0 until chunkSamples) {
                        // Slightly clipped sine wave for maximum perceived loudness on phone speakers
                        val raw = sin(phase) * 1.25
                        val clamped = raw.coerceIn(-1.0, 1.0)
                        buffer[i] = (clamped * Short.MAX_VALUE * 0.95).toInt().toShort()
                        phase += phaseInc
                    }
                    if (!sirenRunning.get()) break
                    track.write(buffer, 0, chunkSamples)
                }
            } catch (_: Exception) {
            } finally {
                sirenRunning.set(false)
                stopEmergencyVibration(context)
                try {
                    track?.stop()
                    track?.release()
                } catch (_: Exception) {
                }
            }
        }.apply {
            name = "MinimedEmergencySiren"
            isDaemon = true
            start()
        }
    }

    fun stopSiren(context: Context) {
        sirenRunning.set(false)
        stopEmergencyVibration(context)
        try {
            sirenThread?.interrupt()
        } catch (_: Exception) {
        }
        sirenThread = null
        restoreAlarmVolume(context)
    }

    fun speakEmergencyVoicePt(context: Context, text: String) {
        val cleanText = text.trim()
        if (cleanText.isEmpty()) return

        // Ensure loudspeaker alarm stream is at maximum volume so bystanders/112 speakerphone hear clearly
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (audioManager != null) {
            try {
                if (previousAlarmVolume == null) {
                    previousAlarmVolume = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
                }
                val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, maxVol, 0)
            } catch (_: Exception) {
            }
        }

        if (ttsEngine == null) {
            pendingSpeechText = cleanText
            ttsReady = false
            ttsEngine = TextToSpeech(context.applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    ttsReady = true
                    val engine = ttsEngine ?: return@TextToSpeech
                    val ptPt = Locale("pt", "PT")
                    val res = engine.setLanguage(ptPt)
                    if (res == TextToSpeech.LANG_MISSING_DATA || res == TextToSpeech.LANG_NOT_SUPPORTED) {
                        engine.setLanguage(Locale("pt"))
                    }
                    engine.setSpeechRate(0.94f)
                    engine.setPitch(1.0f)
                    engine.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ALARM)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) {}
                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {}
                    })
                    val queued = pendingSpeechText
                    pendingSpeechText = null
                    if (!queued.isNullOrBlank()) {
                        dispatchTtsSpeak(engine, queued)
                    }
                }
            }
        } else if (ttsReady) {
            dispatchTtsSpeak(ttsEngine!!, cleanText)
        } else {
            pendingSpeechText = cleanText
        }
    }

    private fun dispatchTtsSpeak(engine: TextToSpeech, text: String) {
        try {
            val params = Bundle().apply {
                putInt(TextToSpeech.Engine.KEY_PARAM_STREAM, AudioManager.STREAM_ALARM)
                putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, 1.0f)
            }
            engine.speak(text, TextToSpeech.QUEUE_FLUSH, params, "minimed_sos_voice_112")
        } catch (_: Exception) {
        }
    }

    fun stopVoice(context: Context) {
        pendingSpeechText = null
        try {
            ttsEngine?.stop()
        } catch (_: Exception) {
        }
        restoreAlarmVolume(context)
    }

    private fun restoreAlarmVolume(context: Context) {
        val prev = previousAlarmVolume ?: return
        if (sirenRunning.get()) return
        try {
            val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            audioManager?.setStreamVolume(AudioManager.STREAM_ALARM, prev, 0)
            previousAlarmVolume = null
        } catch (_: Exception) {
        }
    }

    private fun startEmergencyVibration(context: Context) {
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            val pattern = longArrayOf(0, 450, 200, 450, 200)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                vibrator?.vibrate(pattern, 0)
            }
        } catch (_: Exception) {
        }
    }

    private fun stopEmergencyVibration(context: Context) {
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            vibrator?.cancel()
        } catch (_: Exception) {
        }
    }
}
