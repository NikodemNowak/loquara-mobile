package io.loquara.mobile

import android.Manifest
import android.app.Activity
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.graphics.Color as AndroidColor
import android.graphics.drawable.Icon as AndroidIcon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Book
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DashboardCustomize
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.loquara.mobile.core.DictationHelpers
import io.loquara.mobile.core.DictationStore
import io.loquara.mobile.core.DictationUiState
import io.loquara.mobile.core.HistoryEntry
import io.loquara.mobile.service.DictationService
import io.loquara.mobile.service.LoquaraTileService
import io.loquara.mobile.ui.LoquaraCard
import io.loquara.mobile.ui.LoquaraColors
import io.loquara.mobile.ui.LoquaraMark
import io.loquara.mobile.ui.LoquaraPillBadge
import io.loquara.mobile.ui.LoquaraTheme
import io.loquara.mobile.ui.LoquaraWaveform
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.delay

class MainActivity : ComponentActivity() {
    companion object {
        private const val START_REQUEST_TTL_MS = 10_000L
        private val startRequestedAt = AtomicLong(0L)

        /**
         * Opens the app and starts recording there, asking for the permission when needed.
         * The activity is exported, so the request itself travels in-process: an intent sent
         * by another app only opens the home screen and never starts the microphone.
         */
        fun startDictationIntent(context: Context): Intent {
            startRequestedAt.set(SystemClock.elapsedRealtime())
            return Intent(context, MainActivity::class.java)
        }

        private fun consumeStartRequest(): Boolean {
            val requestedAt = startRequestedAt.getAndSet(0L)
            return requestedAt != 0L && SystemClock.elapsedRealtime() - requestedAt <= START_REQUEST_TTL_MS
        }
    }

    /** True until the screen has handled a request from the tile or the keyboard. */
    private var startRequested by mutableStateOf(false)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (consumeStartRequest()) startRequested = true
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(AndroidColor.parseColor("#0F0F0F")),
            navigationBarStyle = SystemBarStyle.dark(AndroidColor.parseColor("#0F0F0F")),
        )
        DictationStore.init(this)
        if (consumeStartRequest()) startRequested = true
        val skipSplash = savedInstanceState != null || startRequested
        setContent {
            LoquaraTheme {
                LoquaraAppRoot(
                    skipSplash = skipSplash,
                    startRequested = startRequested,
                    onStartHandled = { startRequested = false },
                )
            }
        }
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

@Composable
private fun LoquaraAppRoot(
    skipSplash: Boolean,
    startRequested: Boolean,
    onStartHandled: () -> Unit,
) {
    var showSplash by remember { mutableStateOf(!skipSplash) }
    val markScale = remember { Animatable(if (skipSplash) 1f else 0.92f) }
    val markAlpha = remember { Animatable(if (skipSplash) 1f else 0f) }

    LaunchedEffect(skipSplash) {
        if (!skipSplash) {
            markAlpha.animateTo(1f, animationSpec = tween(durationMillis = 220, easing = FastOutSlowInEasing))
            markScale.animateTo(1f, animationSpec = tween(durationMillis = 240, easing = FastOutSlowInEasing))
            delay(90)
            showSplash = false
        }
    }

    Box(modifier = Modifier.fillMaxSize().background(LoquaraColors.Bg)) {
        LoquaraMobileScreen(startRequested, onStartHandled)

        AnimatedVisibility(
            visible = showSplash,
            enter = fadeIn(tween(0)),
            exit = fadeOut(animationSpec = tween(durationMillis = 280, easing = FastOutSlowInEasing)),
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(LoquaraColors.Bg),
                contentAlignment = Alignment.Center,
            ) {
                Column(
                    modifier = Modifier
                        .scale(markScale.value)
                        .alpha(markAlpha.value),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    LoquaraMark(size = 56.dp)
                    Text(
                        text = "Loquara",
                        style = MaterialTheme.typography.headlineSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = LoquaraColors.TextPrimary,
                    )
                }
            }
        }
    }
}

private enum class LoquaraTab(val label: String, val icon: ImageVector) {
    Home("Dyktowanie", Icons.Rounded.Mic),
    History("Historia", Icons.Rounded.History),
    Vocabulary("Słownik", Icons.Rounded.Book),
    Settings("Ustawienia", Icons.Rounded.Settings),
}

@Composable
fun LoquaraMobileScreen(startRequested: Boolean = false, onStartHandled: () -> Unit = {}) {
    val ctx = LocalContext.current
    val state by DictationStore.state.collectAsState()
    var selectedTab by rememberSaveable { mutableIntStateOf(0) }
    var micPermissionPermanentlyDenied by remember { mutableStateOf(false) }
    var showTileSetupDialog by remember { mutableStateOf(false) }

    val permLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { granted ->
        if (granted[Manifest.permission.RECORD_AUDIO] == true) {
            micPermissionPermanentlyDenied = false
            DictationService.toggle(ctx)
        } else {
            val activity = ctx.findActivity()
            micPermissionPermanentlyDenied = activity != null &&
                !ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.RECORD_AUDIO)
            DictationStore.setError("Brak uprawnienia do mikrofonu")
        }
    }

    fun requestRecord() {
        if (DictationService.hasMicPermission(ctx)) {
            micPermissionPermanentlyDenied = false
            DictationService.toggle(ctx)
            return
        }
        val perms = buildList {
            add(Manifest.permission.RECORD_AUDIO)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }.toTypedArray()
        permLauncher.launch(perms)
    }

    LaunchedEffect(startRequested) {
        if (!startRequested) return@LaunchedEffect
        selectedTab = 0
        onStartHandled()
        // Without a model the home tab already shows the download card.
        if (state.modelInstalled && !state.isRecording) requestRecord()
    }

    fun openAppSettings() {
        val intent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", ctx.packageName, null),
        )
        runCatching { ctx.startActivity(intent) }
    }

    fun openKeyboardSettings() {
        runCatching { ctx.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS)) }
            .onFailure { DictationStore.setError("Nie można otworzyć ustawień klawiatury") }
    }

    fun requestAddTile() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val sbm = ctx.getSystemService(StatusBarManager::class.java)
            if (sbm != null) {
                runCatching {
                    sbm.requestAddTileService(
                        ComponentName(ctx, LoquaraTileService::class.java),
                        ctx.getString(R.string.tile_label),
                        AndroidIcon.createWithResource(ctx, R.drawable.ic_mic),
                        ContextCompat.getMainExecutor(ctx),
                    ) { /* result handled by system UI */ }
                }.onFailure {
                    showTileSetupDialog = true
                }
                return
            }
        }
        showTileSetupDialog = true
    }

    if (showTileSetupDialog) {
        AlertDialog(
            onDismissRequest = { showTileSetupDialog = false },
            containerColor = LoquaraColors.SurfaceRaised,
            titleContentColor = LoquaraColors.TextPrimary,
            textContentColor = LoquaraColors.TextMuted,
            title = { Text("Kafelek Szybkich ustawień") },
            text = {
                Text("1. Rozwiń pasek powiadomień Androida dwa razy.\n2. Dotknij ikony edycji (ołówek).\n3. Przeciągnij „Loquara Dyktowanie” na górę.")
            },
            confirmButton = {
                TextButton(onClick = { showTileSetupDialog = false }) {
                    Text("OK", color = LoquaraColors.Accent)
                }
            },
        )
    }

    Scaffold(
        modifier = Modifier.fillMaxSize(),
        containerColor = LoquaraColors.Bg,
        topBar = {
            LoquaraHeader(state = state)
        },
        bottomBar = {
            LoquaraBottomBar(
                selectedIndex = selectedTab,
                onSelect = { selectedTab = it },
            )
        },
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            when (LoquaraTab.entries[selectedTab]) {
                LoquaraTab.Home -> HomeTab(
                    state = state,
                    micPermissionPermanentlyDenied = micPermissionPermanentlyDenied && !DictationService.hasMicPermission(ctx),
                    onToggleRecord = {
                        if (state.isRecording) DictationService.toggle(ctx) else requestRecord()
                    },
                    onDownloadModel = { DictationStore.downloadModel(ctx) },
                    onCopyText = { DictationStore.copyToClipboard(ctx, it) },
                    onOpenKeyboardSettings = { openKeyboardSettings() },
                    onOpenAppSettings = { openAppSettings() },
                    onAddTile = { requestAddTile() },
                    onDismissError = { DictationStore.clearError() },
                )
                LoquaraTab.History -> HistoryTab(
                    history = state.history,
                    onCopy = { DictationStore.copyToClipboard(ctx, it) },
                    onDelete = { DictationStore.deleteHistoryItem(ctx, it) },
                    onClearAll = { DictationStore.clearHistory(ctx) },
                )
                LoquaraTab.Vocabulary -> VocabularyTab(
                    vocabulary = state.vocabulary,
                    onAddTerm = { DictationStore.addVocabTerm(ctx, it) },
                    onRemoveTerm = { DictationStore.removeVocabTerm(ctx, it) },
                )
                LoquaraTab.Settings -> SettingsTab(
                    state = state,
                    onSelectLanguage = { DictationStore.setLanguage(ctx, it) },
                    onRedownloadModel = { DictationStore.downloadModel(ctx, force = true) },
                    onOpenKeyboardSettings = { openKeyboardSettings() },
                )
            }
        }
    }
}

@Composable
private fun LoquaraHeader(state: DictationUiState) {
    val (statusLabel, dotColor, textColor, bgColor, borderColor) = when {
        state.isRecording -> StatusStyle(
            label = "Słucham…",
            dot = LoquaraColors.Recording,
            text = LoquaraColors.Recording,
            bg = LoquaraColors.RecordingSoft,
            border = LoquaraColors.Recording.copy(alpha = 0.35f),
        )
        state.isTranscribing -> StatusStyle(
            label = "Dekodowanie…",
            dot = LoquaraColors.Warning,
            text = LoquaraColors.Warning,
            bg = LoquaraColors.SurfaceRaised,
            border = LoquaraColors.Warning.copy(alpha = 0.35f),
        )
        state.isDownloadingModel -> StatusStyle(
            label = "Pobieranie modelu…",
            dot = LoquaraColors.Warning,
            text = LoquaraColors.TextMuted,
            bg = LoquaraColors.PillBg,
            border = LoquaraColors.PillBorder,
        )
        !state.modelInstalled -> StatusStyle(
            label = "Brak modelu",
            dot = LoquaraColors.Warning,
            text = LoquaraColors.Warning,
            bg = LoquaraColors.SurfaceRaised,
            border = LoquaraColors.PillBorder,
        )
        else -> StatusStyle(
            label = "Gotowy · TinyASR",
            dot = LoquaraColors.Success,
            text = LoquaraColors.TextMuted,
            bg = LoquaraColors.PillBg,
            border = LoquaraColors.PillBorder,
        )
    }

    Surface(
        color = LoquaraColors.Chrome,
        border = BorderStroke(0.dp, Color.Transparent),
    ) {
        Column(modifier = Modifier.fillMaxWidth().statusBarsPadding()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    LoquaraMark(size = 24.dp)
                    Text(
                        text = "Loquara",
                        style = MaterialTheme.typography.headlineSmall,
                        color = LoquaraColors.TextPrimary,
                    )
                }
                LoquaraPillBadge(
                    text = statusLabel,
                    containerColor = bgColor,
                    contentColor = textColor,
                    borderColor = borderColor,
                    dotColor = dotColor,
                )
            }
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(1.dp)
                    .background(LoquaraColors.SurfaceBorder)
            )
        }
    }
}

private data class StatusStyle(
    val label: String,
    val dot: Color,
    val text: Color,
    val bg: Color,
    val border: Color,
)

@Composable
private fun LoquaraBottomBar(
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
) {
    Surface(color = LoquaraColors.Chrome) {
        Column(modifier = Modifier.fillMaxWidth().navigationBarsPadding()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(1.dp)
                    .background(LoquaraColors.SurfaceBorder)
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
            ) {
                LoquaraTab.entries.forEachIndexed { index, tab ->
                    val selected = index == selectedIndex
                    val tint = if (selected) LoquaraColors.TextPrimary else LoquaraColors.TextFaint
                    val pillColor = if (selected) LoquaraColors.SurfaceRaised else Color.Transparent
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(14.dp))
                            .clickable { onSelect(index) }
                            .padding(vertical = 4.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(pillColor)
                                .padding(horizontal = 16.dp, vertical = 5.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = tab.icon,
                                contentDescription = null,
                                tint = tint,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                        Text(
                            text = tab.label,
                            style = MaterialTheme.typography.labelSmall,
                            color = tint,
                            maxLines = 1,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun HomeTab(
    state: DictationUiState,
    micPermissionPermanentlyDenied: Boolean,
    onToggleRecord: () -> Unit,
    onDownloadModel: () -> Unit,
    onCopyText: (String) -> Unit,
    onOpenKeyboardSettings: () -> Unit,
    onOpenAppSettings: () -> Unit,
    onAddTile: () -> Unit,
    onDismissError: () -> Unit,
) {
    var copiedLast by remember { mutableStateOf(false) }
    LaunchedEffect(copiedLast) {
        if (copiedLast) {
            delay(1800)
            copiedLast = false
        }
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (!state.modelInstalled) {
            item {
                LoquaraCard(
                    containerColor = LoquaraColors.Surface,
                    borderColor = LoquaraColors.Warning.copy(alpha = 0.28f),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Download,
                            contentDescription = null,
                            tint = LoquaraColors.Warning,
                            modifier = Modifier.size(20.dp),
                        )
                        Text(
                            text = "Model TinyASR (PL/CS/SK) · ~32 MiB",
                            style = MaterialTheme.typography.titleMedium,
                        )
                    }
                    Text(
                        text = "Działa w 100% offline na CPU telefonu bez wysyłania głosu do chmury.",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    if (state.isDownloadingModel) {
                        if (state.downloadProgress > 0f) {
                            LinearProgressIndicator(
                                progress = { state.downloadProgress },
                                modifier = Modifier.fillMaxWidth().clip(CircleShape),
                                color = LoquaraColors.Accent,
                                trackColor = LoquaraColors.SurfaceActive,
                            )
                        } else {
                            LinearProgressIndicator(
                                modifier = Modifier.fillMaxWidth().clip(CircleShape),
                                color = LoquaraColors.Accent,
                                trackColor = LoquaraColors.SurfaceActive,
                            )
                        }
                        state.downloadStatus?.let {
                            Text(it, style = MaterialTheme.typography.labelSmall, color = LoquaraColors.TextMuted)
                        }
                    }
                    Button(
                        onClick = onDownloadModel,
                        enabled = !state.isDownloadingModel,
                        shape = CircleShape,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = LoquaraColors.Accent,
                            contentColor = LoquaraColors.OnAccent,
                            disabledContainerColor = LoquaraColors.SurfaceActive,
                            disabledContentColor = LoquaraColors.TextFaint,
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(if (state.isDownloadingModel) "Pobieranie…" else "Pobierz model")
                    }
                }
            }
        }

        state.error?.let { err ->
            item {
                LoquaraCard(
                    containerColor = LoquaraColors.RecordingSoft,
                    borderColor = LoquaraColors.Danger.copy(alpha = 0.4f),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Row(
                            modifier = Modifier.weight(1f),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.ErrorOutline,
                                contentDescription = null,
                                tint = LoquaraColors.Danger,
                                modifier = Modifier.size(18.dp),
                            )
                            Text(
                                text = err,
                                style = MaterialTheme.typography.bodySmall,
                                color = LoquaraColors.Danger,
                            )
                        }
                        IconButton(onClick = onDismissError, modifier = Modifier.size(48.dp)) {
                            Icon(
                                imageVector = Icons.Rounded.Close,
                                contentDescription = "Zamknij błąd",
                                tint = LoquaraColors.Danger,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                    if (micPermissionPermanentlyDenied) {
                        OutlinedButton(
                            onClick = onOpenAppSettings,
                            shape = CircleShape,
                            border = BorderStroke(1.dp, LoquaraColors.Danger.copy(alpha = 0.5f)),
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = LoquaraColors.Danger),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text("Otwórz ustawienia aplikacji")
                        }
                    }
                }
            }
        }

        // Hero record control + live waveform
        item {
            LoquaraCard(
                containerColor = LoquaraColors.Surface,
                borderColor = if (state.isRecording) {
                    LoquaraColors.Recording.copy(alpha = 0.35f)
                } else {
                    LoquaraColors.SurfaceBorder
                },
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(18.dp),
                ) {
                    HeroRecordButton(
                        isRecording = state.isRecording,
                        isTranscribing = state.isTranscribing,
                        enabled = state.modelInstalled && !state.isTranscribing,
                        onClick = onToggleRecord,
                    )

                    Text(
                        text = when {
                            state.isRecording -> "Mów teraz · dotknij aby zakończyć"
                            state.isTranscribing -> "Dekodowanie TinyASR…"
                            !state.modelInstalled -> "Najpierw pobierz model TinyASR"
                            else -> "Dotknij, aby rozpocząć dyktowanie (${state.language.uppercase()})"
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = if (state.isRecording) LoquaraColors.Recording else LoquaraColors.TextMuted,
                    )

                    LoquaraWaveform(
                        level = state.level,
                        isActive = state.isRecording,
                        modifier = Modifier.fillMaxWidth().height(40.dp).padding(horizontal = 8.dp),
                        barCount = 28,
                    )
                }
            }
        }

        // Latest transcript card
        if (state.lastText.isNotEmpty()) {
            item {
                val mult = DictationHelpers.formatRealtimeMultiplier(state.lastDurationMs, state.lastDecodeMs)
                LoquaraCard(
                    onClick = {
                        onCopyText(state.lastText)
                        copiedLast = true
                    },
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = "Ostatnia transkrypcja",
                            style = MaterialTheme.typography.labelMedium,
                        )
                        AnimatedVisibility(visible = copiedLast, enter = fadeIn(), exit = fadeOut()) {
                            LoquaraPillBadge(
                                text = "Skopiowano",
                                containerColor = LoquaraColors.SuccessSoft,
                                contentColor = LoquaraColors.Success,
                                borderColor = LoquaraColors.Success.copy(alpha = 0.3f),
                            )
                        }
                        if (!copiedLast) {
                            Icon(
                                imageVector = Icons.Rounded.ContentCopy,
                                contentDescription = "Kopiuj ostatnią transkrypcję",
                                tint = LoquaraColors.TextFaint,
                                modifier = Modifier.size(16.dp),
                            )
                        }
                    }

                    Text(
                        text = state.lastText,
                        style = MaterialTheme.typography.bodyMedium,
                        color = LoquaraColors.TextPrimary,
                    )

                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        LoquaraPillBadge(
                            text = "${DictationHelpers.formatDurationSeconds(state.lastDurationMs)} → ${state.lastDecodeMs} ms",
                            containerColor = LoquaraColors.SurfaceRaised,
                            borderColor = LoquaraColors.SurfaceBorder,
                        )
                        if (mult != null) {
                            LoquaraPillBadge(
                                text = mult,
                                containerColor = LoquaraColors.SuccessSoft,
                                contentColor = LoquaraColors.Success,
                                borderColor = LoquaraColors.Success.copy(alpha = 0.25f),
                            )
                        }
                    }
                }
            }
        }

        // Quick actions row
        item {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                LoquaraCard(
                    modifier = Modifier.weight(1f),
                    containerColor = LoquaraColors.Surface,
                    onClick = onOpenKeyboardSettings,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Keyboard,
                        contentDescription = null,
                        tint = LoquaraColors.Accent,
                        modifier = Modifier.size(20.dp),
                    )
                    Text(
                        text = "Klawiatura",
                        style = MaterialTheme.typography.titleSmall,
                    )
                    Text(
                        text = "Włącz Loquara Voice w systemie",
                        style = MaterialTheme.typography.labelSmall,
                        color = LoquaraColors.TextFaint,
                    )
                }

                LoquaraCard(
                    modifier = Modifier.weight(1f),
                    containerColor = LoquaraColors.Surface,
                    onClick = onAddTile,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.DashboardCustomize,
                        contentDescription = null,
                        tint = LoquaraColors.Success,
                        modifier = Modifier.size(20.dp),
                    )
                    Text(
                        text = "Kafelek",
                        style = MaterialTheme.typography.titleSmall,
                    )
                    Text(
                        text = "Dodaj w Szybkich ustawieniach",
                        style = MaterialTheme.typography.labelSmall,
                        color = LoquaraColors.TextFaint,
                    )
                }
            }
        }
    }
}

@Composable
private fun HeroRecordButton(
    isRecording: Boolean,
    isTranscribing: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val infiniteTransition = rememberInfiniteTransition(label = "recordPulse")
    val pulseScale by infiniteTransition.animateFloat(
        initialValue = 1f,
        targetValue = 1.24f,
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 1000, easing = FastOutSlowInEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "pulseScale",
    )
    val pulseAlpha by infiniteTransition.animateFloat(
        initialValue = 0.55f,
        targetValue = 0f,
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 1000, easing = FastOutSlowInEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "pulseAlpha",
    )

    Box(
        modifier = Modifier.size(128.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (isRecording) {
            Box(
                modifier = Modifier
                    .size(100.dp)
                    .scale(pulseScale)
                    .clip(CircleShape)
                    .background(LoquaraColors.Recording.copy(alpha = pulseAlpha * 0.35f))
                    .border(2.dp, LoquaraColors.Recording.copy(alpha = pulseAlpha), CircleShape)
            )
        }

        val containerColor = when {
            isRecording -> LoquaraColors.RecordingSoft
            isTranscribing -> LoquaraColors.SurfaceRaised
            enabled -> LoquaraColors.Accent
            else -> LoquaraColors.SurfaceActive
        }
        val contentColor = when {
            isRecording -> LoquaraColors.Recording
            isTranscribing -> LoquaraColors.TextMuted
            enabled -> LoquaraColors.OnAccent
            else -> LoquaraColors.TextFaint
        }
        val borderStroke = when {
            isRecording -> BorderStroke(2.dp, LoquaraColors.Recording)
            isTranscribing -> BorderStroke(1.dp, LoquaraColors.Warning.copy(alpha = 0.45f))
            else -> null
        }

        Surface(
            modifier = Modifier
                .size(96.dp)
                .clip(CircleShape)
                .clickable(enabled = enabled, onClick = onClick),
            shape = CircleShape,
            color = containerColor,
            border = borderStroke,
        ) {
            Box(contentAlignment = Alignment.Center) {
                if (isTranscribing) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(32.dp),
                        color = LoquaraColors.Warning,
                        strokeWidth = 3.dp,
                    )
                } else {
                    Icon(
                        imageVector = if (isRecording) Icons.Rounded.Stop else Icons.Rounded.Mic,
                        contentDescription = if (isRecording) "Zatrzymaj" else "Dyktuj",
                        tint = contentColor,
                        modifier = Modifier.size(38.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun HistoryTab(
    history: List<HistoryEntry>,
    onCopy: (String) -> Unit,
    onDelete: (Long) -> Unit,
    onClearAll: () -> Unit,
) {
    val focusManager = LocalFocusManager.current
    var query by remember { mutableStateOf("") }
    var showClearDialog by remember { mutableStateOf(false) }
    var copiedId by remember { mutableLongStateOf(-1L) }

    LaunchedEffect(copiedId) {
        if (copiedId != -1L) {
            delay(1500)
            copiedId = -1L
        }
    }

    val filtered = remember(history, query) {
        DictationHelpers.filterHistory(history, query)
    }

    if (showClearDialog) {
        AlertDialog(
            onDismissRequest = { showClearDialog = false },
            containerColor = LoquaraColors.SurfaceRaised,
            titleContentColor = LoquaraColors.TextPrimary,
            textContentColor = LoquaraColors.TextMuted,
            title = { Text("Wyczyścić historię?") },
            text = { Text("Wszystkie zapisane transkrypcje (${history.size}) zostaną usunięte z urządzenia.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        onClearAll()
                        showClearDialog = false
                    }
                ) {
                    Text("Wyczyść", color = LoquaraColors.Danger)
                }
            },
            dismissButton = {
                TextButton(onClick = { showClearDialog = false }) {
                    Text("Anuluj", color = LoquaraColors.TextMuted)
                }
            },
        )
    }

    Column(
        modifier = Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = { Text("Szukaj w historii…", color = LoquaraColors.TextFaint) },
            leadingIcon = {
                Icon(Icons.Rounded.Search, contentDescription = null, tint = LoquaraColors.TextFaint)
            },
            trailingIcon = {
                if (query.isNotEmpty()) {
                    IconButton(onClick = { query = "" }) {
                        Icon(Icons.Rounded.Close, contentDescription = "Wyczyść", tint = LoquaraColors.TextFaint)
                    }
                }
            },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { focusManager.clearFocus() }),
            shape = RoundedCornerShape(14.dp),
            colors = OutlinedTextFieldDefaults.colors(
                focusedContainerColor = LoquaraColors.Surface,
                unfocusedContainerColor = LoquaraColors.Surface,
                focusedBorderColor = LoquaraColors.PillBorder,
                unfocusedBorderColor = LoquaraColors.SurfaceBorder,
                focusedTextColor = LoquaraColors.TextPrimary,
                unfocusedTextColor = LoquaraColors.TextPrimary,
                cursorColor = LoquaraColors.Accent,
            ),
            modifier = Modifier.fillMaxWidth(),
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = if (query.isBlank()) {
                    "Transkrypcje (${history.size})"
                } else {
                    "Wyniki (${filtered.size})"
                },
                style = MaterialTheme.typography.labelMedium,
            )
            if (history.isNotEmpty()) {
                TextButton(
                    onClick = { showClearDialog = true },
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                ) {
                    Text("Wyczyść wszystko", color = LoquaraColors.Danger, style = MaterialTheme.typography.labelMedium)
                }
            }
        }

        if (filtered.isEmpty()) {
            Box(
                modifier = Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = if (history.isEmpty()) "Brak zapisanych transkrypcji" else "Brak wyników dla „$query”",
                    style = MaterialTheme.typography.bodySmall,
                    color = LoquaraColors.TextFaint,
                )
            }
        } else {
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                contentPadding = PaddingValues(bottom = 16.dp),
            ) {
                items(filtered, key = { it.id }) { item ->
                    val isCopied = copiedId == item.id
                    LoquaraCard(
                        onClick = {
                            onCopy(item.text)
                            copiedId = item.id
                        },
                    ) {
                        Text(
                            text = item.text,
                            style = MaterialTheme.typography.bodyMedium,
                            maxLines = 6,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                LoquaraPillBadge(
                                    text = "${DictationHelpers.formatDurationSeconds(item.durationMs)} → ${item.decodeMs} ms",
                                    containerColor = LoquaraColors.SurfaceRaised,
                                    borderColor = LoquaraColors.SurfaceBorder,
                                )
                                if (isCopied) {
                                    LoquaraPillBadge(
                                        text = "Skopiowano",
                                        containerColor = LoquaraColors.SuccessSoft,
                                        contentColor = LoquaraColors.Success,
                                        borderColor = LoquaraColors.Success.copy(alpha = 0.3f),
                                    )
                                }
                            }
                            IconButton(
                                onClick = { onDelete(item.id) },
                                modifier = Modifier.size(48.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.DeleteOutline,
                                    contentDescription = "Usuń transkrypcję",
                                    tint = LoquaraColors.TextFaint,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun VocabularyTab(
    vocabulary: List<String>,
    onAddTerm: (String) -> Unit,
    onRemoveTerm: (String) -> Unit,
) {
    val focusManager = LocalFocusManager.current
    var newTerm by remember { mutableStateOf("") }

    fun submitTerm() {
        val cleaned = DictationHelpers.normalizeVocabTerm(newTerm)
        if (cleaned.isNotEmpty()) {
            onAddTerm(cleaned)
            newTerm = ""
            focusManager.clearFocus()
        }
    }

    Column(
        modifier = Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        LoquaraCard(
            containerColor = LoquaraColors.Surface,
            borderColor = LoquaraColors.SurfaceBorder,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.Bolt,
                    contentDescription = null,
                    tint = LoquaraColors.Success,
                    modifier = Modifier.size(18.dp),
                )
                Text(
                    text = "Kontekstowe podpowiedzi BPE",
                    style = MaterialTheme.typography.titleSmall,
                )
                LoquaraPillBadge(
                    text = "0 ms narzutu",
                    containerColor = LoquaraColors.SuccessSoft,
                    contentColor = LoquaraColors.Success,
                    borderColor = LoquaraColors.Success.copy(alpha = 0.25f),
                )
            }
            Text(
                text = "Dodaj nazwy własne, nazwiska, marki lub terminy techniczne. TinyASR wzmacnia je natywnie podczas dekodowania BPE bez spowalniania transkrypcji.",
                style = MaterialTheme.typography.bodySmall,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            OutlinedTextField(
                value = newTerm,
                onValueChange = { newTerm = it },
                placeholder = { Text("Np. Loquara, TinyASR, Kowalski", color = LoquaraColors.TextFaint) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitTerm() }),
                shape = RoundedCornerShape(14.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedContainerColor = LoquaraColors.Surface,
                    unfocusedContainerColor = LoquaraColors.Surface,
                    focusedBorderColor = LoquaraColors.PillBorder,
                    unfocusedBorderColor = LoquaraColors.SurfaceBorder,
                    focusedTextColor = LoquaraColors.TextPrimary,
                    unfocusedTextColor = LoquaraColors.TextPrimary,
                    cursorColor = LoquaraColors.Accent,
                ),
                modifier = Modifier.weight(1f),
            )
            Button(
                onClick = { submitTerm() },
                enabled = newTerm.isNotBlank(),
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = LoquaraColors.Accent,
                    contentColor = LoquaraColors.OnAccent,
                    disabledContainerColor = LoquaraColors.SurfaceRaised,
                    disabledContentColor = LoquaraColors.TextFaint,
                ),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 15.dp),
            ) {
                Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                Text("Dodaj")
            }
        }

        if (vocabulary.isEmpty()) {
            Box(
                modifier = Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = "Słownik jest pusty — dodaj pierwsze słowo powyżej",
                    style = MaterialTheme.typography.bodySmall,
                    color = LoquaraColors.TextFaint,
                )
            }
        } else {
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                contentPadding = PaddingValues(bottom = 16.dp),
            ) {
                items(vocabulary, key = { it }) { term ->
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp),
                        color = LoquaraColors.Surface,
                        border = BorderStroke(1.dp, LoquaraColors.SurfaceBorder),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 14.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = term,
                                style = MaterialTheme.typography.bodyMedium,
                                color = LoquaraColors.TextPrimary,
                                modifier = Modifier.weight(1f),
                            )
                            IconButton(
                                onClick = { onRemoveTerm(term) },
                                modifier = Modifier.size(48.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.DeleteOutline,
                                    contentDescription = "Usuń $term",
                                    tint = LoquaraColors.TextFaint,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsTab(
    state: DictationUiState,
    onSelectLanguage: (String) -> Unit,
    onRedownloadModel: () -> Unit,
    onOpenKeyboardSettings: () -> Unit,
) {
    val languages = listOf(
        "pl" to "Polski",
        "cs" to "Čeština",
        "sk" to "Slovenčina",
    )

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Language selector
        item {
            LoquaraCard {
                Text("Język rozpoznawania", style = MaterialTheme.typography.titleMedium)
                Text(
                    "TinyASR obsługuje natywnie trzy języki zachodniosłowiańskie offline.",
                    style = MaterialTheme.typography.bodySmall,
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    languages.forEach { (code, name) ->
                        val selected = state.language == code
                        Surface(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(12.dp))
                                .clickable { onSelectLanguage(code) },
                            shape = RoundedCornerShape(12.dp),
                            color = if (selected) LoquaraColors.Accent else LoquaraColors.SurfaceRaised,
                            border = BorderStroke(
                                1.dp,
                                if (selected) LoquaraColors.Accent else LoquaraColors.SurfaceBorder,
                            ),
                        ) {
                            Column(
                                modifier = Modifier.padding(vertical = 10.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                Text(
                                    text = code.uppercase(),
                                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                                    color = if (selected) LoquaraColors.OnAccent else LoquaraColors.TextPrimary,
                                )
                                Text(
                                    text = name,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = if (selected) LoquaraColors.OnAccent.copy(alpha = 0.75f) else LoquaraColors.TextMuted,
                                )
                            }
                        }
                    }
                }
            }
        }

        // Model status card
        item {
            LoquaraCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Model offline", style = MaterialTheme.typography.titleMedium)
                    LoquaraPillBadge(
                        text = if (state.modelInstalled) "Zainstalowany" else "Brak",
                        containerColor = if (state.modelInstalled) LoquaraColors.SuccessSoft else LoquaraColors.RecordingSoft,
                        contentColor = if (state.modelInstalled) LoquaraColors.Success else LoquaraColors.Recording,
                        borderColor = if (state.modelInstalled) {
                            LoquaraColors.Success.copy(alpha = 0.3f)
                        } else {
                            LoquaraColors.Recording.copy(alpha = 0.3f)
                        },
                        dotColor = if (state.modelInstalled) LoquaraColors.Success else LoquaraColors.Recording,
                    )
                }
                Text(
                    "TinyASR PL/CS/SK · ~32 MiB · Silero VAD",
                    style = MaterialTheme.typography.bodySmall,
                )
                if (state.isDownloadingModel) {
                    LinearProgressIndicator(
                        modifier = Modifier.fillMaxWidth().clip(CircleShape),
                        color = LoquaraColors.Accent,
                        trackColor = LoquaraColors.SurfaceActive,
                    )
                }
                OutlinedButton(
                    onClick = onRedownloadModel,
                    enabled = !state.isDownloadingModel,
                    shape = CircleShape,
                    border = BorderStroke(1.dp, LoquaraColors.PillBorder),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = LoquaraColors.TextPrimary),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Icon(
                        imageVector = if (state.modelInstalled) Icons.Rounded.Refresh else Icons.Rounded.Download,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(if (state.modelInstalled) "Zweryfikuj / pobierz ponownie" else "Pobierz model")
                }
            }
        }

        // Keyboard shortcut
        item {
            LoquaraCard {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Rounded.Keyboard, contentDescription = null, tint = LoquaraColors.Accent, modifier = Modifier.size(20.dp))
                    Text("Klawiatura głosowa", style = MaterialTheme.typography.titleMedium)
                }
                Text(
                    "Włącz „Loquara Voice” w ustawieniach metod wprowadzania, aby dyktować w dowolnej aplikacji bez przełączania okien.",
                    style = MaterialTheme.typography.bodySmall,
                )
                OutlinedButton(
                    onClick = onOpenKeyboardSettings,
                    shape = CircleShape,
                    border = BorderStroke(1.dp, LoquaraColors.PillBorder),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = LoquaraColors.TextPrimary),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Otwórz ustawienia klawiatury")
                }
            }
        }

        // Quick Settings Tile setup guide
        item {
            LoquaraCard {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Rounded.DashboardCustomize, contentDescription = null, tint = LoquaraColors.Success, modifier = Modifier.size(20.dp))
                    Text("Kafelek Szybkich ustawień", style = MaterialTheme.typography.titleMedium)
                }
                Text(
                    "1. Rozwiń pasek powiadomień Androida dwa razy.\n2. Dotknij ikony edycji (ołówek).\n3. Przeciągnij „Loquara Dyktowanie” na górę.",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }

        // Version info
        item {
            LoquaraCard(
                containerColor = LoquaraColors.Chrome,
                borderColor = LoquaraColors.SurfaceBorder,
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        LoquaraMark(size = 18.dp, color = LoquaraColors.TextMuted, secondaryColor = LoquaraColors.TextFaint)
                        Text("Loquara Mobile", style = MaterialTheme.typography.titleSmall)
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = null,
                            tint = LoquaraColors.Success,
                            modifier = Modifier.size(14.dp),
                        )
                        Text(
                            text = "v${BuildConfig.VERSION_NAME}",
                            style = MaterialTheme.typography.labelSmall,
                            color = LoquaraColors.TextFaint,
                        )
                    }
                }
            }
        }
    }
}
