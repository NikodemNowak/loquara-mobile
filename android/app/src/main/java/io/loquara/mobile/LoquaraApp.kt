package io.loquara.mobile

import android.app.Application
import io.loquara.mobile.core.DictationStore

class LoquaraApp : Application() {
    override fun onCreate() {
        super.onCreate()
        DictationStore.init(this)
    }
}
