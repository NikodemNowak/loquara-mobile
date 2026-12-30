package io.loquara.mobile

import android.content.Context
import android.content.Intent
import androidx.activity.ComponentActivity

class MainActivity : ComponentActivity() {
    companion object {
        fun dictate(context: Context) = Intent(context, MainActivity::class.java)
    }
}
