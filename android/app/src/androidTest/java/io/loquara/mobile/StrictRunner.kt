package io.loquara.mobile

import android.app.Application
import android.os.StrictMode
import android.os.strictmode.Violation
import androidx.test.runner.AndroidJUnitRunner
import java.util.concurrent.CopyOnWriteArrayList

/** Watches the app for work that makes the screen wait and for what is never closed. */
class StrictRunner : AndroidJUnitRunner() {
    override fun callApplicationOnCreate(app: Application) {
        // Before there is a screen, the app loads the core and reads its settings.
        super.callApplicationOnCreate(app)
        StrictMode.setThreadPolicy(
            StrictMode.ThreadPolicy.Builder().detectAll().penaltyListener(Runnable::run, ::remember).build()
        )
        StrictMode.setVmPolicy(
            StrictMode.VmPolicy.Builder()
                .detectActivityLeaks()
                .detectLeakedClosableObjects()
                .detectLeakedRegistrationObjects()
                .detectLeakedSqlLiteObjects()
                .detectIncorrectContextUse()
                .detectUnsafeIntentLaunch()
                .penaltyListener(Runnable::run, ::remember)
                .build()
        )
    }

    companion object {
        private val found = CopyOnWriteArrayList<Violation>()

        /** Those of the app itself, each place once, without the recording that stands in for the microphone. */
        fun violations(): List<String> = found.map { it.stackTraceToString() }
            .filter { "at io.loquara.mobile." in it.replace(TESTS, "") && "AudioSources.kt" !in it }
            .distinct()

        private val TESTS = Regex("""at io\.loquara\.mobile\.(StrictRunner|DictationEndToEndTest).*""")

        private fun remember(violation: Violation) {
            found += violation
        }
    }
}
