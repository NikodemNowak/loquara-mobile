package io.loquara.mobile.service

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import io.loquara.mobile.MainActivity
import io.loquara.mobile.core.DictationStore
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Invisible step between the tile and the microphone service. Android denies the microphone to
 * a service started from the background, but not to one started while an activity is on screen.
 * Closes as soon as recording runs, so the user stays in the app they were using.
 */
class DictationStartActivity : ComponentActivity() {
    private var requested = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        DictationStore.init(this)
        if (savedInstanceState != null) finish()
    }

    override fun onResume() {
        super.onResume()
        if (requested || isFinishing) return
        requested = true
        val state = DictationStore.state.value
        if (state.isRecording || state.isTranscribing || !DictationService.canStart(this)) {
            finish()
            return
        }
        DictationStore.clearError()
        runCatching { DictationService.toggle(this) }.onFailure {
            DictationStore.setError(DictationService.MIC_BLOCKED)
        }
        lifecycleScope.launch {
            withTimeoutOrNull(START_TIMEOUT_MS) {
                DictationStore.state.first { it.isRecording || it.error != null }
            }
            // The home screen shows what went wrong.
            if (!DictationStore.state.value.isRecording) {
                startActivity(Intent(this@DictationStartActivity, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            finish()
        }
    }

    private companion object {
        const val START_TIMEOUT_MS = 3_000L
    }
}
