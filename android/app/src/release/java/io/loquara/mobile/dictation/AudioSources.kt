package io.loquara.mobile.dictation

import android.content.Context

@Suppress("UNUSED_PARAMETER")
fun openAudioSource(context: Context): AudioSource = Microphone()
