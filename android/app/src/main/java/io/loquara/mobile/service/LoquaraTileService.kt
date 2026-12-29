package io.loquara.mobile.service

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import io.loquara.mobile.MainActivity
import io.loquara.mobile.core.DictationStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/** Quick Settings Tile: one tap from any app starts/stops offline dictation. */
class LoquaraTileService : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var stateJob: Job? = null

    override fun onStartListening() {
        super.onStartListening()
        DictationStore.init(this)
        stateJob?.cancel()
        stateJob = scope.launch {
            DictationStore.state.collect { st ->
                updateTile(st.isRecording)
            }
        }
    }

    override fun onStopListening() {
        stateJob?.cancel()
        stateJob = null
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        DictationStore.init(this)
        val recording = DictationStore.state.value.isRecording
        if (!recording && !DictationService.canStart(this)) {
            openApp()
            return
        }
        // Android may refuse a microphone service started from the background; the app can then
        // start it itself because it is visible.
        runCatching { DictationService.toggle(this) }.onFailure { openApp() }
        updateTile(DictationStore.state.value.isRecording)
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun openApp() {
        val intent = MainActivity.startDictationIntent(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(
                PendingIntent.getActivity(
                    this, 2, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            )
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun updateTile(isRecording: Boolean) {
        qsTile?.apply {
            state = if (isRecording) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
            updateTile()
        }
    }

    override fun onDestroy() {
        stateJob?.cancel()
        stateJob = null
        scope.cancel()
        super.onDestroy()
    }
}
