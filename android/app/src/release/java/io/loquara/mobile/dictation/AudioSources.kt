package io.loquara.mobile.dictation

import android.content.Context
import io.loquara.mobile.settings.MicrophoneChoice

fun openAudioSource(context: Context, choice: MicrophoneChoice): AudioSource = Microphone(context, choice)
