package com.secgo.kiosk

import android.content.Context
import android.media.AudioManager
import android.media.ToneGenerator
import android.speech.tts.TextToSpeech
import android.util.Log
import java.util.Locale

class KioskAudioFeedback(context: Context) {
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var toneGenerator: ToneGenerator? = null

    init {
        try {
            toneGenerator = ToneGenerator(AudioManager.STREAM_MUSIC, 85)
        } catch (e: Exception) {
            Log.w(TAG, "ToneGenerator unavailable: ${e.message}")
        }

        try {
            tts = TextToSpeech(context.applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    val result = tts?.setLanguage(Locale.SIMPLIFIED_CHINESE)
                    ttsReady = result != TextToSpeech.LANG_MISSING_DATA &&
                        result != TextToSpeech.LANG_NOT_SUPPORTED
                    if (!ttsReady) {
                        val fallback = tts?.setLanguage(Locale.CHINA)
                        ttsReady = fallback != TextToSpeech.LANG_MISSING_DATA &&
                            fallback != TextToSpeech.LANG_NOT_SUPPORTED
                    }
                    if (ttsReady) {
                        tts?.setSpeechRate(1.05f)
                    } else {
                        Log.w(TAG, "TextToSpeech Chinese language unavailable (result=$result)")
                    }
                } else {
                    ttsReady = false
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "TextToSpeech init failed: ${e.message}")
        }
    }

    fun playScanSuccess() {
        try {
            toneGenerator?.startTone(ToneGenerator.TONE_PROP_BEEP, 110)
        } catch (_: Exception) {
        }
    }

    fun playScanError() {
        try {
            toneGenerator?.startTone(ToneGenerator.TONE_PROP_NACK, 260)
        } catch (_: Exception) {
        }
    }

    fun playPaymentSuccess() {
        try {
            toneGenerator?.startTone(ToneGenerator.TONE_PROP_ACK, 220)
        } catch (_: Exception) {
        }
    }

    fun isTtsReady(): Boolean = ttsReady

    fun speak(text: String): Boolean {
        val clean = text.trim()
        if (clean.isEmpty() || !ttsReady) return false
        return try {
            val rc = tts?.speak(
                clean,
                TextToSpeech.QUEUE_FLUSH,
                null,
                "secgo_${System.currentTimeMillis()}",
            )
            val ok = rc == TextToSpeech.SUCCESS
            if (!ok) {
                Log.w(TAG, "TTS speak returned non-success code=$rc")
            }
            ok
        } catch (e: Exception) {
            Log.w(TAG, "TTS speak failed: ${e.message}")
            false
        }
    }

    fun release() {
        try {
            toneGenerator?.release()
        } catch (_: Exception) {
        }
        toneGenerator = null
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Exception) {
        }
        tts = null
        ttsReady = false
    }

    companion object {
        private const val TAG = "SecGoAudio"
    }
}
