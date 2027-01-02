package io.loquara.mobile.dictation

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import io.loquara.mobile.MainActivity
import io.loquara.mobile.app
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Invisible step between the tile and [DictationService]. Android denies the microphone to a
 * service started from the background, but not to one started while an activity is on screen.
 * Closes as soon as recording runs, so the user stays in the app they were using.
 */
class DictationStartActivity : ComponentActivity() {
    private var requested = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) finish()
    }

    override fun onResume() {
        super.onResume()
        if (requested || isFinishing) return
        requested = true
        val state = app.dictation.state
        if (state.value.phase != Phase.Idle) return finish()
        DictationService.start(this, surface = OfferSurface.Notification)
        lifecycleScope.launch {
            val started = withTimeoutOrNull(TIMEOUT_MS) { state.first { it.phase != Phase.Idle || it.error != null } }
            // The app's screen shows what went wrong.
            if (started == null || started.error != null) {
                startActivity(
                    Intent(this@DictationStartActivity, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }
            finish()
        }
    }

    private companion object {
        const val TIMEOUT_MS = 3_000L
    }
}
