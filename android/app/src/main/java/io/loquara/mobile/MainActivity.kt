package io.loquara.mobile

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.ui.LoquaraUi
import io.loquara.mobile.ui.theme.LoquaraTheme

class MainActivity : ComponentActivity() {
    private var shouldDictate by mutableStateOf(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        shouldDictate = takeRequest()
        setContent {
            val settings by app.settings.settings.collectAsStateWithLifecycle()
            LoquaraTheme(settings.theme) {
                LoquaraUi(app, shouldDictate, onDictateHandled = { shouldDictate = false })
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (takeRequest()) shouldDictate = true
    }

    companion object {
        private const val REQUEST_LIFETIME_MS = 10_000L
        private var requestedAt: Long? = null

        /**
         * Opens the app and starts dictating. The request stays in memory instead of the intent,
         * because any app can send an intent here and must not be able to turn on the microphone.
         */
        fun dictate(context: Context): Intent {
            requestedAt = SystemClock.elapsedRealtime()
            return Intent(context, MainActivity::class.java)
        }

        private fun takeRequest(): Boolean {
            val at = requestedAt ?: return false
            requestedAt = null
            return SystemClock.elapsedRealtime() - at < REQUEST_LIFETIME_MS
        }
    }
}
