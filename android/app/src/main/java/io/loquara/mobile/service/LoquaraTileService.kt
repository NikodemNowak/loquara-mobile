package io.loquara.mobile.service

import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import io.loquara.mobile.core.DictationStore

/** Quick Settings Tile: one tap from any app starts/stops offline dictation. */
class LoquaraTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        DictationStore.init(this)
        updateTile()
    }

    override fun onClick() {
        super.onClick()
        DictationStore.init(this)
        DictationService.toggle(this)
        updateTile()
    }

    private fun updateTile() {
        qsTile?.apply {
            state = if (DictationStore.state.value.isRecording) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
            updateTile()
        }
    }
}
