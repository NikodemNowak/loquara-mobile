package io.loquara.mobile

import android.app.Application
import android.os.StrictMode
import android.os.strictmode.Violation
import androidx.test.runner.AndroidJUnitRunner
import java.util.concurrent.CopyOnWriteArrayList

/** Watches from the start of the app for work that makes the screen wait and for what is never closed. */
class StrictRunner : AndroidJUnitRunner() {
    override fun callApplicationOnCreate(app: Application) {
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
        super.callApplicationOnCreate(app)
    }

    companion object {
        private val found = CopyOnWriteArrayList<Violation>()

        /** Those of the app itself, each place once. */
        fun violations(): List<String> = found.map { it.stackTraceToString() }
            .filter { "at io.loquara.mobile." in it.replace(TESTS, "") }
            .distinct()

        private val TESTS = Regex("""at io\.loquara\.mobile\.(StrictRunner|DictationEndToEndTest).*""")

        private fun remember(violation: Violation) {
            found += violation
        }
    }
}
