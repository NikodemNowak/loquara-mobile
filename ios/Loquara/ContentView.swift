import AppIntents
import SwiftUI
import UIKit

// MARK: - Live Keyboard Detection

private enum LoquaraKeyboardStatus {
    static func isEnabled() -> Bool {
        let bundleId = (Bundle.main.bundleIdentifier ?? "io.loquara.mobile").lowercased()
        // Handle Sideloadly/free-Apple-ID team-ID suffixes by checking prefix match.
        if let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") {
            let found = keyboards.contains { entry in
                let lower = entry.lowercased()
                return lower.hasPrefix(bundleId)
                    || lower.contains("io.loquara.mobile")
                    || lower.contains("loquarakeyboard")
            }
            if found { return true }
        }
        let modes = UITextInputMode.activeInputModes
        return modes.contains { mode in
            let desc = String(describing: mode).lowercased()
            let lang = (mode.primaryLanguage ?? "").lowercased()
            return desc.contains(bundleId)
                || desc.contains("io.loquara")
                || desc.contains("loquarakeyboard")
                || lang.contains("loquara")
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var controller: RecordingController

    init() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = UIColor(red: 0x0F / 255.0, green: 0x0F / 255.0, blue: 0x0F / 255.0, alpha: 1.0)
        tabAppearance.shadowColor = UIColor.white.withAlphaComponent(0.08)

        let normalAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor(red: 0x8F / 255.0, green: 0x8F / 255.0, blue: 0x8F / 255.0, alpha: 1.0)
        ]
        let selectedAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor(red: 0xEC / 255.0, green: 0xEC / 255.0, blue: 0xEC / 255.0, alpha: 1.0)
        ]
        tabAppearance.stackedLayoutAppearance.normal.iconColor = UIColor(red: 0x8F / 255.0, green: 0x8F / 255.0, blue: 0x8F / 255.0, alpha: 1.0)
        tabAppearance.stackedLayoutAppearance.normal.titleTextAttributes = normalAttrs
        tabAppearance.stackedLayoutAppearance.selected.iconColor = UIColor(red: 0xEC / 255.0, green: 0xEC / 255.0, blue: 0xEC / 255.0, alpha: 1.0)
        tabAppearance.stackedLayoutAppearance.selected.titleTextAttributes = selectedAttrs
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = UIColor(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x14 / 255.0, alpha: 1.0)
        navAppearance.shadowColor = .clear
        navAppearance.titleTextAttributes = [.foregroundColor: UIColor(red: 0xF4 / 255.0, green: 0xF4 / 255.0, blue: 0xF4 / 255.0, alpha: 1.0)]
        navAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor(red: 0xF4 / 255.0, green: 0xF4 / 255.0, blue: 0xF4 / 255.0, alpha: 1.0)]
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
    }

    var body: some View {
        ZStack {
            TabView {
                HomeTabView()
                    .tabItem { Label("Dyktowanie", systemImage: "mic.fill") }

                HistoryTabView()
                    .tabItem { Label("Historia", systemImage: "clock.fill") }

                VocabularyTabView()
                    .tabItem { Label("Słownik", systemImage: "text.book.closed.fill") }

                SettingsTabView()
                    .tabItem { Label("Ustawienia", systemImage: "slider.horizontal.3") }
            }
            .tint(LoquaraColors.accent)
            .background(LoquaraColors.bg.ignoresSafeArea())

            if controller.showQuickOverlay {
                QuickDictationOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(5)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: controller.showQuickOverlay)
    }
}

// MARK: - Dyktowanie (Home)

private struct HomeTabView: View {
    @EnvironmentObject var controller: RecordingController
    @Environment(\.scenePhase) private var scenePhase
    @State private var copiedFeedback = false
    @State private var pulseRing = false
    @State private var showSetupSheet = false
    @State private var keyboardActive = LoquaraKeyboardStatus.isEnabled()

    private var statusInfo: (text: String, color: Color, pulsing: Bool) {
        if controller.isRecording {
            return ("Słucham…", LoquaraColors.recording, true)
        } else if controller.isTranscribing {
            return ("Dekodowanie…", LoquaraColors.warning, true)
        } else if controller.isDownloading {
            return ("Pobieranie modelu…", LoquaraColors.warning, true)
        } else if !controller.modelInstalled {
            return ("Brak modelu TinyASR", LoquaraColors.danger, false)
        } else {
            return ("Gotowy · TinyASR", LoquaraColors.success, false)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LoquaraColors.bg.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 20) {
                        headerBar

                        if !controller.modelInstalled {
                            modelDownloadCard
                        }

                        if let err = controller.error {
                            errorBanner(err)
                        }

                        heroRecorderSection

                        if !controller.lastText.isEmpty {
                            latestTranscriptCard
                        }

                        setupBannerCard
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSetupSheet) {
                SetupSheetView()
            }
            .onAppear {
                keyboardActive = LoquaraKeyboardStatus.isEnabled()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    keyboardActive = LoquaraKeyboardStatus.isEnabled()
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 10) {
                LoquaraMark(
                    color: controller.isRecording ? LoquaraColors.recording : LoquaraColors.markPrimary,
                    secondaryColor: controller.isRecording ? LoquaraColors.recording.opacity(0.65) : LoquaraColors.lavender,
                    size: 24
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text("Loquara")
                        .font(.system(size: 26, weight: .medium))
                        .tracking(-0.7)
                        .foregroundStyle(LoquaraColors.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("Offline · \(controller.language.uppercased())")
                        .font(.system(size: 12))
                        .foregroundStyle(LoquaraColors.muted)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            LoquaraStatusPill(
                text: statusInfo.text,
                dotColor: statusInfo.color,
                pulsing: statusInfo.pulsing
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.top, 4)
    }

    private var modelDownloadCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(LoquaraColors.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Model TinyASR (PL / CS / SK)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LoquaraColors.text)
                    Text("~32 MiB · 100% offline na CPU iPhone'a")
                        .font(.system(size: 13))
                        .foregroundStyle(LoquaraColors.muted)
                }
                Spacer()
            }

            if controller.isDownloading {
                VStack(alignment: .leading, spacing: 8) {
                    if let progress = controller.downloadProgress, progress > 0 {
                        ProgressView(value: progress)
                            .tint(LoquaraColors.accent)
                        Text("Pobieranie i weryfikacja modelu… \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(LoquaraColors.muted)
                    } else {
                        HStack(spacing: 10) {
                            ProgressView()
                                .tint(LoquaraColors.accent)
                            Text("Pobieranie i weryfikacja modelu…")
                                .font(.system(size: 13))
                                .foregroundStyle(LoquaraColors.muted)
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                Button {
                    controller.downloadModel()
                } label: {
                    Text("Pobierz model (~32 MiB)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LoquaraColors.accentText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(LoquaraColors.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .loquaraCard()
    }

    private func errorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(LoquaraColors.danger)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(LoquaraColors.danger)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Button {
                    controller.error = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LoquaraColors.danger)
                        .frame(width: 44, height: 44)
                }
                .padding(-12)
                .accessibilityLabel("Zamknij komunikat")
            }
            if controller.micPermissionDenied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape.fill")
                            .font(.caption.weight(.semibold))
                        Text("Otwórz Ustawienia")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(LoquaraColors.accentText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(LoquaraColors.danger, in: Capsule())
                }
            }
        }
        .padding(12)
        .background(LoquaraColors.recordingSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LoquaraColors.danger.opacity(0.32), lineWidth: 1)
        )
    }

    private var heroRecorderSection: some View {
        VStack(spacing: 18) {
            ZStack {
                if controller.isRecording {
                    Circle()
                        .fill(LoquaraColors.recordingSoft)
                        .frame(width: 212, height: 212)
                        .scaleEffect(pulseRing ? 1.12 : 0.96)
                        .opacity(pulseRing ? 0.45 : 0.85)
                        .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: pulseRing)

                    Circle()
                        .strokeBorder(LoquaraColors.recording.opacity(0.45), lineWidth: 1.5)
                        .frame(width: 192, height: 192)
                        .scaleEffect(pulseRing ? 1.06 : 0.98)
                        .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: pulseRing)
                } else {
                    Circle()
                        .fill(LoquaraColors.surface)
                        .frame(width: 192, height: 192)
                        .overlay(
                            Circle()
                                .strokeBorder(LoquaraColors.surfaceBorder, lineWidth: 1)
                        )
                }

                Button {
                    controller.toggle()
                } label: {
                    VStack(spacing: 8) {
                        if controller.isTranscribing {
                            ProgressView()
                                .tint(LoquaraColors.accentText)
                                .scaleEffect(1.3)
                        } else {
                            Image(systemName: controller.isRecording ? "stop.fill" : "mic.fill")
                                .font(.system(size: 38, weight: .semibold))
                        }
                        Text(buttonTitle)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(width: 154, height: 154)
                    .background(
                        Circle()
                            .fill(controller.isRecording ? LoquaraColors.recording : LoquaraColors.accent)
                    )
                    .foregroundStyle(LoquaraColors.accentText)
                }
                .disabled(!controller.modelInstalled || controller.isTranscribing || controller.isStarting)
                .opacity((!controller.modelInstalled || controller.isTranscribing) ? 0.55 : 1.0)
                .scaleEffect(controller.isRecording ? 0.97 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.7), value: controller.isRecording)
            }
            .frame(height: 224)
            .onChange(of: controller.isRecording) { _, recording in
                pulseRing = recording
            }
            .onAppear {
                pulseRing = controller.isRecording
            }

            LoquaraWaveform(
                level: controller.level,
                isRecording: controller.isRecording,
                isTranscribing: controller.isTranscribing
            )
            .padding(.horizontal, 16)
            .accessibilityLabel("Poziom głośności mikrofonu")

            if controller.isRecording {
                HStack(spacing: 7) {
                    Circle()
                        .fill(LoquaraColors.recording)
                        .frame(width: 6, height: 6)
                    Text(RecordingController.formatElapsed(controller.recordingElapsed))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(LoquaraColors.text)
                    Text("· Dotknij, aby zatrzymać")
                        .font(.system(size: 13))
                        .foregroundStyle(LoquaraColors.faint)
                }
            } else {
                Text("Dotknij, aby rozpocząć · 100% lokalnie na CPU")
                    .font(.system(size: 13))
                    .foregroundStyle(LoquaraColors.faint)
            }
        }
        .padding(.vertical, 6)
    }

    private var buttonTitle: String {
        if controller.isRecording {
            return "Zatrzymaj"
        } else if controller.isTranscribing {
            return "Dekodowanie…"
        } else {
            return "Dyktuj"
        }
    }

    private var latestTranscriptCard: some View {
        Button {
            controller.copyToClipboard(controller.lastText)
            withAnimation(.easeOut(duration: 0.18)) {
                copiedFeedback = true
            }
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                await MainActor.run {
                    withAnimation(.easeIn(duration: 0.2)) {
                        copiedFeedback = false
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Ostatnia transkrypcja")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LoquaraColors.muted)
                    Spacer()
                    if copiedFeedback {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                            Text("Skopiowano")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(LoquaraColors.success)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(LoquaraColors.successSoft, in: Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    } else {
                        Label("Kopiuj", systemImage: "doc.on.doc")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(LoquaraColors.faint)
                    }
                }

                Text(controller.lastText)
                    .font(.system(size: 14))
                    .foregroundStyle(LoquaraColors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.lastDurationMs > 0 || controller.lastDecodeMs > 0 {
                    HStack(spacing: 8) {
                        speedChip("\(String(format: "%.1f", Double(controller.lastDurationMs) / 1000.0)) s")
                        speedChip("\(controller.lastDecodeMs) ms")
                        if let mult = controller.lastRealtimeMultiplier {
                            Text("\(mult)× RT")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(LoquaraColors.success)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(LoquaraColors.successSoft, in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }
            .loquaraCard()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Kopiuje ostatnią transkrypcję do schowka.")
    }

    private func speedChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(LoquaraColors.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(LoquaraColors.surfaceRaised, in: Capsule())
    }

    private var setupBannerCard: some View {
        Button {
            showSetupSheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.below.rectangle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(LoquaraColors.accent)
                    .frame(width: 34, height: 34)
                    .background(LoquaraColors.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text("Konfiguracja")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(LoquaraColors.text)
                        keyboardBadge(active: keyboardActive)
                    }
                    Text("Klawiatura Voice, pełny dostęp, Action Button i Skróty")
                        .font(.system(size: 12))
                        .foregroundStyle(LoquaraColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LoquaraColors.faint)
            }
            .loquaraCard(padding: 14, cornerRadius: 15)
        }
        .buttonStyle(.plain)
    }
}

private func keyboardBadge(active: Bool) -> some View {
    Text(active ? "Aktywna ✓" : "Wymaga włączenia")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(active ? LoquaraColors.success : LoquaraColors.warning)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule(style: .continuous)
                .fill(active ? LoquaraColors.successSoft : LoquaraColors.warning.opacity(0.14))
        )
}

// MARK: - Smart "Opened from Keyboard" Quick-Dictation Overlay

private struct QuickDictationOverlay: View {
    @EnvironmentObject var controller: RecordingController
    @State private var copied = false

    private var hasCompletedResult: Bool {
        !controller.isRecording && !controller.isTranscribing && controller.quickOverlayResult != nil
    }

    private var completedText: String {
        controller.quickOverlayResult ?? ""
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.68)
                .ignoresSafeArea()
                .onTapGesture {
                    if !controller.isRecording && !controller.isTranscribing {
                        controller.dismissQuickOverlay()
                    }
                }

            VStack(spacing: 18) {
                // Header pill (matches desktop RecorderOverlay.css)
                HStack(spacing: 10) {
                    LoquaraMark(
                        color: controller.isRecording ? LoquaraColors.recording : LoquaraColors.markPrimary,
                        secondaryColor: controller.isRecording ? LoquaraColors.recording.opacity(0.65) : LoquaraColors.lavender,
                        size: 20
                    )

                    Text("Loquara")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LoquaraColors.text)

                    Spacer()

                    if controller.isRecording {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(LoquaraColors.recording)
                                .frame(width: 7, height: 7)
                            Text(RecordingController.formatElapsed(controller.recordingElapsed))
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(LoquaraColors.recording)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(LoquaraColors.recordingSoft, in: Capsule())
                    } else if controller.isTranscribing {
                        HStack(spacing: 6) {
                            ProgressView()
                                .tint(LoquaraColors.warning)
                                .scaleEffect(0.75)
                            Text("TinyASR…")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(LoquaraColors.warning)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(LoquaraColors.warning.opacity(0.14), in: Capsule())
                    } else if hasCompletedResult && !completedText.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                            Text("\(controller.lastDecodeMs) ms")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(LoquaraColors.success)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(LoquaraColors.successSoft, in: Capsule())
                    }
                }

                // Body
                if controller.isRecording || controller.isTranscribing {
                    LoquaraWaveform(
                        level: controller.level,
                        isRecording: controller.isRecording,
                        isTranscribing: controller.isTranscribing,
                        barCount: 23
                    )
                    .padding(.vertical, 4)

                    Text(
                        controller.isRecording
                            ? "Możesz wrócić do poprzedniej aplikacji — nagrywam dalej. Zakończ przyciskiem „Zatrzymaj” na klawiaturze albo tutaj."
                            : "Dekodowanie lokalne TinyASR…"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(LoquaraColors.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    if controller.isRecording {
                        HStack(spacing: 12) {
                            Button {
                                controller.cancelRecording()
                            } label: {
                                Text("Anuluj")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(LoquaraColors.muted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(LoquaraColors.surfaceRaised, in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(LoquaraColors.pillBorder, lineWidth: 1)
                                    )
                            }

                            Button {
                                controller.stopAndTranscribe()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "stop.fill")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("Stop")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundStyle(LoquaraColors.accentText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(LoquaraColors.recording, in: Capsule())
                            }
                        }
                        .padding(.top, 2)
                    }
                } else if hasCompletedResult && !completedText.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Gotowe ✓ · \(controller.lastDecodeMs) ms · tekst skopiowany do schowka")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(LoquaraColors.success)

                        Text(completedText)
                            .font(.system(size: 14))
                            .foregroundStyle(LoquaraColors.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(LoquaraColors.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(LoquaraColors.surfaceBorder, lineWidth: 1)
                            )

                        Text("Wróć do aplikacji — klawiatura wklei automatycznie")
                            .font(.system(size: 12))
                            .foregroundStyle(LoquaraColors.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 12) {
                        Button {
                            controller.copyToClipboard(completedText)
                            copied = true
                            Task {
                                try? await Task.sleep(nanoseconds: 1_200_000_000)
                                await MainActor.run { copied = false }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 12))
                                Text(copied ? "Skopiowano" : "Kopiuj")
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundStyle(LoquaraColors.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(LoquaraColors.surfaceRaised, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(LoquaraColors.pillBorder, lineWidth: 1)
                            )
                        }

                        Button {
                            controller.dismissQuickOverlay()
                        } label: {
                            Text("Zamknij")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(LoquaraColors.accentText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(LoquaraColors.accent, in: Capsule())
                        }
                    }
                } else if controller.error == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(LoquaraColors.muted)
                        Text("Uruchamiam mikrofon…")
                            .font(.system(size: 14))
                            .foregroundStyle(LoquaraColors.muted)
                    }
                    .padding(.vertical, 10)
                } else {
                    Text(controller.error ?? "")
                        .font(.system(size: 14))
                        .foregroundStyle(LoquaraColors.muted)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 12) {
                        Button {
                            controller.startRecording()
                        } label: {
                            Text("Nagraj ponownie")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(LoquaraColors.text)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(LoquaraColors.surfaceRaised, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(LoquaraColors.pillBorder, lineWidth: 1)
                                )
                        }

                        Button {
                            controller.dismissQuickOverlay()
                        } label: {
                            Text("Zamknij")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(LoquaraColors.accentText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(LoquaraColors.accent, in: Capsule())
                        }
                    }
                }
            }
            .padding(20)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LoquaraColors.pillBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                    .padding(0.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(LoquaraColors.pillBorder, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 28, x: 0, y: 14)
            .padding(.horizontal, 20)
        }
    }
}

// MARK: - Konfiguracja (Setup Sheet)

private struct SetupSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyboardActive = LoquaraKeyboardStatus.isEnabled()

    var body: some View {
        NavigationStack {
            ZStack {
                LoquaraColors.bg.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        // Header intro
                        HStack(spacing: 12) {
                            LoquaraMark(size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Konfiguracja")
                                    .font(.system(size: 28, weight: .medium))
                                    .tracking(-0.7)
                                    .foregroundStyle(LoquaraColors.text)
                                Text("Klawiatura Voice, pełny dostęp i szybki start")
                                    .font(.system(size: 13))
                                    .foregroundStyle(LoquaraColors.muted)
                            }
                        }
                        .padding(.bottom, 2)

                        // Keyboard live status card
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("KLAWIATURA LOQUARA")
                                    .font(.caption2.weight(.semibold))
                                    .tracking(0.6)
                                    .foregroundStyle(LoquaraColors.faint)
                                Spacer()
                                keyboardBadge(active: keyboardActive)
                            }

                            setupStepRow(
                                number: "1",
                                title: "Dodaj klawiaturę",
                                detail: "Ustawienia → Ogólne → Klawiatura → Klawiatury → Dodaj nową klawiaturę → Loquara"
                            )

                            setupStepRow(
                                number: "2",
                                title: "Zezwól na pełny dostęp (Allow Full Access)",
                                detail: "Loquara Voice → Zezwól na pełny dostęp. Jest używany wyłącznie do odczytu gotowego tekstu ze wspólnego App Group — zero internetu i zero telemetrii."
                            )

                            Button {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "gearshape.fill")
                                        .font(.system(size: 13))
                                    Text("Otwórz Ustawienia")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundStyle(LoquaraColors.accentText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(LoquaraColors.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .padding(.top, 2)
                        }
                        .loquaraCard()

                        // Action Button & Shortcuts
                        VStack(alignment: .leading, spacing: 12) {
                            Text("ACTION BUTTON & SKRÓTY")
                                .font(.caption2.weight(.semibold))
                                .tracking(0.6)
                                .foregroundStyle(LoquaraColors.faint)

                            setupStepRow(
                                number: "3",
                                title: "Przycisk czynności (Action Button)",
                                detail: "Ustawienia → Przycisk czynności → Skrót → Loquara: Dyktowanie"
                            )

                            setupStepRow(
                                number: "4",
                                title: "Centrum sterowania (iOS 18)",
                                detail: "Rozsuń Centrum sterowania → „+” → Dodaj kontrolkę → wybierz „Loquara”."
                            )

                            if #available(iOS 16.0, *) {
                                ShortcutsLink()
                                    .shortcutsLinkStyle(.darkOutline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 4)
                            }
                        }
                        .loquaraCard()

                        // Sideloadly tip
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(LoquaraColors.lavender)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Wskazówka Sideloadly")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(LoquaraColors.text)
                                Text("Podczas instalacji z darmowym Apple ID zachowaj włączoną opcję PlugIns, aby rozszerzenia klawiatury i widgetu zostały poprawnie podpisane.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LoquaraColors.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .loquaraCard(padding: 14, cornerRadius: 14)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Gotowe") {
                        dismiss()
                    }
                    .foregroundStyle(LoquaraColors.accent)
                }
            }
            .onAppear {
                keyboardActive = LoquaraKeyboardStatus.isEnabled()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    keyboardActive = LoquaraKeyboardStatus.isEnabled()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func setupStepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(LoquaraColors.accentText)
                .frame(width: 22, height: 22)
                .background(LoquaraColors.accent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(LoquaraColors.text)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(LoquaraColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Historia (History)

private struct HistoryTabView: View {
    @EnvironmentObject var controller: RecordingController
    @State private var query = ""
    @State private var copiedId: String?
    @State private var showClearConfirm = false

    private var filtered: [LoquaraShared.HistoryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return controller.history }
        return controller.history.filter { $0.text.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LoquaraColors.bg.ignoresSafeArea()

                if filtered.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "clock")
                            .font(.largeTitle)
                            .foregroundStyle(LoquaraColors.faint)
                        Text(query.isEmpty ? "Brak nagrań w historii" : "Brak wyników dla „\(query)”")
                            .font(.system(size: 14))
                            .foregroundStyle(LoquaraColors.muted)
                    }
                    .padding()
                } else {
                    List {
                        ForEach(filtered) { item in
                            historyRow(item)
                                .listRowBackground(LoquaraColors.bg)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        controller.deleteHistoryItem(id: item.id)
                                    } label: {
                                        Label("Usuń", systemImage: "trash")
                                    }
                                    .tint(LoquaraColors.danger)
                                }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(LoquaraColors.bg)
                }
            }
            .navigationTitle("Historia")
            .searchable(text: $query, prompt: "Szukaj w transkrypcjach…")
            .toolbar {
                if !controller.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Wyczyść") {
                            showClearConfirm = true
                        }
                        .foregroundStyle(LoquaraColors.danger)
                    }
                }
            }
            .confirmationDialog(
                "Wyczyścić całą historię?",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("Wyczyść wszystko", role: .destructive) {
                    controller.clearHistory()
                }
                Button("Anuluj", role: .cancel) {}
            }
        }
    }

    private func historyRow(_ item: LoquaraShared.HistoryItem) -> some View {
        Button {
            controller.copyToClipboard(item.text)
            withAnimation(.easeOut(duration: 0.16)) {
                copiedId = item.id
            }
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await MainActor.run {
                    if copiedId == item.id {
                        withAnimation(.easeIn(duration: 0.18)) {
                            copiedId = nil
                        }
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.text)
                    .font(.system(size: 14))
                    .foregroundStyle(LoquaraColors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 8) {
                    Text("\(String(format: "%.1f", Double(item.durationMs) / 1000.0)) s → \(item.decodeMs) ms")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(LoquaraColors.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(LoquaraColors.surfaceRaised, in: Capsule())

                    if let mult = item.realtimeMultiplier {
                        Text("\(mult)× RT")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(LoquaraColors.success)
                    }

                    Spacer()

                    if copiedId == item.id {
                        Text("Skopiowano ✓")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(LoquaraColors.success)
                    } else {
                        Text(item.createdAt, style: .time)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(LoquaraColors.faint)
                    }
                }
            }
            .loquaraCard(padding: 14, cornerRadius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Kopiuje transkrypcję do schowka.")
    }
}

// MARK: - Słownik (Vocabulary)

private struct VocabularyTabView: View {
    @EnvironmentObject var controller: RecordingController
    @State private var newTerm = ""
    @FocusState private var isTermFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                LoquaraColors.bg.ignoresSafeArea()

                VStack(spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "bolt.fill")
                            .font(.subheadline)
                            .foregroundStyle(LoquaraColors.success)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Context biasing · 0 ms narzutu")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(LoquaraColors.text)
                            Text("Dodaj nazwy własne, akronimy i terminy branżowe. TinyASR wzmacnia je podczas dekodowania bez spowalniania.")
                                .font(.system(size: 13))
                                .foregroundStyle(LoquaraColors.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .loquaraCard(padding: 13, cornerRadius: 14)
                    .padding(.horizontal, 16)

                    HStack(spacing: 10) {
                        TextField("Nowe słowo lub nazwa własna", text: $newTerm)
                            .font(.system(size: 14))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($isTermFocused)
                            .foregroundStyle(LoquaraColors.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(LoquaraColors.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(LoquaraColors.surfaceBorder, lineWidth: 1)
                            )
                            .onSubmit {
                                submitTerm()
                            }

                        Button {
                            submitTerm()
                        } label: {
                            Text("Dodaj")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(LoquaraColors.accentText)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .background(LoquaraColors.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
                    }
                    .padding(.horizontal, 16)

                    if controller.vocabulary.isEmpty {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "text.book.closed")
                                .font(.largeTitle)
                                .foregroundStyle(LoquaraColors.faint)
                            Text("Słownik jest pusty")
                                .font(.system(size: 14))
                                .foregroundStyle(LoquaraColors.muted)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(controller.vocabulary, id: \.self) { term in
                                HStack {
                                    Text(term)
                                        .font(.system(size: 14))
                                        .foregroundStyle(LoquaraColors.text)
                                    Spacer()
                                    Image(systemName: "waveform")
                                        .font(.caption)
                                        .foregroundStyle(LoquaraColors.faint)
                                }
                                .loquaraCard(padding: 13, cornerRadius: 12)
                                .listRowBackground(LoquaraColors.bg)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        controller.removeVocabTerm(term)
                                    } label: {
                                        Label("Usuń", systemImage: "trash")
                                    }
                                    .tint(LoquaraColors.danger)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .background(LoquaraColors.bg)
                    }
                }
                .padding(.top, 8)
            }
            .navigationTitle("Słownik")
        }
    }

    private func submitTerm() {
        let trimmed = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        controller.addVocab(trimmed)
        newTerm = ""
        isTermFocused = false
    }
}

// MARK: - Ustawienia (Settings)

private struct SettingsTabView: View {
    @EnvironmentObject var controller: RecordingController
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSetupSheet = false
    @State private var keyboardActive = LoquaraKeyboardStatus.isEnabled()

    private let languages: [(code: String, label: String)] = [
        ("pl", "Polski (PL)"),
        ("cs", "Čeština (CS)"),
        ("sk", "Slovenčina (SK)")
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                LoquaraColors.bg.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        // The system large title does not appear above this scroll view.
                        Text("Ustawienia")
                            .font(.largeTitle.bold())
                            .foregroundStyle(LoquaraColors.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)

                        if !LoquaraShared.isAppGroupAvailable {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(LoquaraColors.warning)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("App Group niedostępny")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(LoquaraColors.warning)
                                    Text("Kontener \(LoquaraShared.appGroupId) jest niedostępny (np. darmowe Apple ID / Sideloadly usunęło uprawnienie). Klawiatura i widget nie będą otrzymywać transkrypcji automatycznie — używaj schowka.")
                                        .font(.system(size: 12))
                                        .foregroundStyle(LoquaraColors.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(13)
                            .background(LoquaraColors.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(LoquaraColors.warning.opacity(0.32), lineWidth: 1)
                            )
                        }

                        // Język
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader("Język transkrypcji")
                            Picker("Język", selection: Binding(
                                get: { controller.language },
                                set: { controller.setLanguage($0) }
                            )) {
                                ForEach(languages, id: \.code) { lang in
                                    Text(lang.label).tag(lang.code)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .loquaraCard()

                        // Model pack
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                sectionHeader("Model offline")
                                Spacer()
                                LoquaraStatusPill(
                                    text: controller.modelInstalled ? "Zainstalowano" : "Brak",
                                    dotColor: controller.modelInstalled ? LoquaraColors.success : LoquaraColors.danger
                                )
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("TinyASR PL / CS / SK · ~32 MiB")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(LoquaraColors.text)
                                Text("Działa w 100% lokalnie na CPU iPhone'a z Silero VAD.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(LoquaraColors.muted)
                            }

                            if controller.isDownloading, let progress = controller.downloadProgress, progress > 0 {
                                ProgressView(value: progress)
                                    .tint(LoquaraColors.accent)
                            }

                            Button {
                                controller.downloadModel()
                            } label: {
                                HStack {
                                    if controller.isDownloading {
                                        ProgressView()
                                            .tint(LoquaraColors.text)
                                    } else {
                                        Image(systemName: controller.modelInstalled ? "arrow.clockwise" : "arrow.down.circle.fill")
                                    }
                                    Text(
                                        controller.isDownloading
                                            ? (controller.downloadProgress.map { "Pobieranie… \(Int(($0 * 100).rounded()))%" } ?? "Pobieranie…")
                                            : (controller.modelInstalled ? "Pobierz ponownie" : "Pobierz model")
                                    )
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundStyle(LoquaraColors.text)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(LoquaraColors.surfaceRaised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(LoquaraColors.surfaceBorder, lineWidth: 1)
                                )
                            }
                            .disabled(controller.isDownloading)
                        }
                        .loquaraCard()

                        // Konfiguracja (Klawiatura, Full Access, Action Button, Shortcuts)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                sectionHeader("Konfiguracja szybkiego dostępu")
                                Spacer()
                                keyboardBadge(active: keyboardActive)
                            }

                            setupStep(
                                number: "1",
                                title: "Klawiatura Loquara Voice",
                                description: "Ustawienia → Ogólne → Klawiatura → Klawiatury → Dodaj „Loquara” i włącz pełny dostęp (tylko App Group)."
                            )
                            setupStep(
                                number: "2",
                                title: "Action Button",
                                description: "Ustawienia → Przycisk czynności → Skrót → wybierz „Loquara: Dyktowanie”."
                            )
                            setupStep(
                                number: "3",
                                title: "Centrum sterowania (iOS 18)",
                                description: "Rozsuń Centrum sterowania → „+” → Dodaj kontrolkę → wybierz „Loquara”."
                            )

                            if #available(iOS 16.0, *) {
                                ShortcutsLink()
                                    .shortcutsLinkStyle(.darkOutline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 2)
                            }

                            Button {
                                showSetupSheet = true
                            } label: {
                                HStack {
                                    Text("Pełna instrukcja konfiguracji")
                                        .font(.system(size: 13, weight: .semibold))
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(LoquaraColors.text)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(LoquaraColors.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(LoquaraColors.surfaceBorder, lineWidth: 1)
                                )
                            }
                        }
                        .loquaraCard()

                        // Wersja & Sideloadly
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader("O aplikacji")
                            infoRow("Wersja", value: appVersion)
                            infoRow("Instalacja", value: "Sideloadly (zachowaj PlugIns)")
                            infoRow("App Group", value: LoquaraShared.appGroupId)
                        }
                        .loquaraCard()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSetupSheet) {
                SetupSheetView()
            }
            .onAppear {
                keyboardActive = LoquaraKeyboardStatus.isEnabled()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    keyboardActive = LoquaraKeyboardStatus.isEnabled()
                }
            }
        }
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(0.6)
            .foregroundStyle(LoquaraColors.faint)
    }

    private func setupStep(number: String, title: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(LoquaraColors.accentText)
                .frame(width: 22, height: 22)
                .background(LoquaraColors.accent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(LoquaraColors.text)
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(LoquaraColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(LoquaraColors.muted)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(LoquaraColors.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
