package io.loquara.mobile.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.ui.components.HeroVoice
import io.loquara.mobile.ui.rememberMicrophoneRequest
import io.loquara.mobile.ui.size

private enum class Step { Welcome, Languages, Microphone, Anywhere }

/** The languages download while the user goes through the remaining steps. */
@Composable
fun OnboardingScreen(app: LoquaraApp) {
    val context = LocalContext.current
    var step by rememberSaveable { mutableStateOf(Step.Welcome) }
    val next = { step = Step.entries[step.ordinal + 1] }
    val microphone = rememberMicrophoneRequest { next() }

    BackHandler(step != Step.Welcome) { step = Step.entries[step.ordinal - 1] }

    AnimatedContent(step, Modifier.windowInsetsPadding(WindowInsets.safeDrawing), label = "step") { shown ->
        when (shown) {
            Step.Welcome -> Page(
                stringResource(R.string.onboarding_title),
                stringResource(R.string.onboarding_body),
                button = stringResource(R.string.common_continue),
                onButton = next
            ) { Box(Modifier.fillMaxSize(), Alignment.Center) { HeroVoice() } }

            Step.Languages -> LanguageStep(app, next)

            Step.Microphone -> Page(
                stringResource(R.string.onboarding_microphone_title),
                stringResource(R.string.onboarding_microphone_body),
                button = stringResource(R.string.onboarding_microphone_button),
                onButton = { if (DictationService.hasPermission(context)) next() else microphone() }
            ) { Box(Modifier.fillMaxSize(), Alignment.Center) { HeroVoice() } }

            Step.Anywhere -> Page(
                stringResource(R.string.anywhere_title),
                body = null,
                button = stringResource(R.string.record_finish),
                onButton = { app.settings.update { it.copy(onboarded = true) } }
            ) { Column(Modifier.verticalScroll(rememberScrollState())) { AnywhereSetup() } }
        }
    }
}

@Composable
private fun LanguageStep(app: LoquaraApp, onNext: () -> Unit) {
    val context = LocalContext.current
    val locales = LocalConfiguration.current.locales
    val catalogue = app.packs.catalogue
    val packs by app.packs.state.collectAsStateWithLifecycle()
    var chosen by rememberSaveable {
        mutableStateOf(
            app.settings.settings.value.languages.ifEmpty {
                catalogue.suggested(List(locales.size()) { locales[it] })
            }
        )
    }
    val installed = packs.installed.orEmpty()
    val bytes = catalogue.downloadBytes(catalogue.missingPacks(chosen, installed), installed)

    Page(
        stringResource(R.string.onboarding_languages_title),
        stringResource(R.string.onboarding_languages_body),
        button = if (bytes > 0) {
            stringResource(R.string.onboarding_download, size(context, bytes))
        } else {
            stringResource(R.string.common_continue)
        },
        buttonEnabled = chosen.isNotEmpty(),
        onButton = {
            // The user may have come back to change the choice.
            (app.settings.settings.value.languages - chosen.toSet()).forEach(app.packs::remove)
            app.packs.add(chosen)
            onNext()
        }
    ) {
        LanguageChecklist(app, chosen.toSet()) { code ->
            chosen = if (code in chosen) chosen - code else chosen + code
        }
    }
}

@Composable
private fun Page(
    title: String,
    body: String?,
    button: String,
    onButton: () -> Unit,
    buttonEnabled: Boolean = true,
    content: @Composable () -> Unit
) {
    Column(Modifier.fillMaxSize()) {
        Column(
            Modifier.padding(start = 24.dp, end = 24.dp, top = 40.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineLarge)
            if (body != null) {
                Text(
                    body,
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) { content() }
        Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Button(onButton, Modifier.fillMaxWidth(), enabled = buttonEnabled) { Text(button) }
        }
    }
}
