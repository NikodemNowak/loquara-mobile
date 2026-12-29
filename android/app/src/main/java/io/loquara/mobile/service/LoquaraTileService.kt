package io.loquara.mobile.service

import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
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
        DictationService.toggle(this)
        updateTile(DictationStore.state.value.isRecording)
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
