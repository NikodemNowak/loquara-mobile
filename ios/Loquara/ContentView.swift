import SwiftUI
import UIKit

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
    }
}

// MARK: - Dyktowanie (Home)

private struct HomeTabView: View {
    @EnvironmentObject var controller: RecordingController
    @State private var copiedFeedback = false
    @State private var pulseRing = false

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

                        quickGuidesSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var headerBar: some View {
        HStack {
            HStack(spacing: 10) {
                LoquaraMark(color: controller.isRecording ? LoquaraColors.recording : LoquaraColors.accent, size: 22)
                Text("Loquara")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(LoquaraColors.text)
            }
            Spacer()
            LoquaraStatusPill(
                text: statusInfo.text,
                dotColor: statusInfo.color,
                pulsing: statusInfo.pulsing
            )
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
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LoquaraColors.text)
                    Text("~32 MiB · 100% offline na CPU iPhone'a")
                        .font(.caption)
                        .foregroundStyle(LoquaraColors.muted)
                }
                Spacer()
            }

            if controller.isDownloading {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(LoquaraColors.accent)
                    Text("Pobieranie i weryfikacja modelu…")
                        .font(.caption)
                        .foregroundStyle(LoquaraColors.muted)
                }
                .padding(.vertical, 4)
            } else {
                Button {
                    controller.downloadModel()
                } label: {
                    Text("Pobierz model (~32 MiB)")
                        .font(.subheadline.weight(.semibold))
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
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(LoquaraColors.danger)
            Text(message)
                .font(.caption)
                .foregroundStyle(LoquaraColors.danger)
                .multilineTextAlignment(.leading)
            Spacer()
        }
        .padding(12)
        .background(LoquaraColors.recordingSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LoquaraColors.danger.opacity(0.32), lineWidth: 1)
        )
    }

    private var heroRecorderSection: some View {
        VStack(spacing: 20) {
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
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(width: 154, height: 154)
                    .background(
                        Circle()
                            .fill(controller.isRecording ? LoquaraColors.recording : LoquaraColors.accent)
                    )
                    .foregroundStyle(LoquaraColors.accentText)
                }
                .disabled(!controller.modelInstalled || controller.isTranscribing)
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

            Text(controller.isRecording ? "Dotknij, aby zatrzymać i transkrybować" : "Język: \(controller.language.uppercased()) · Offline CPU")
                .font(.caption)
                .foregroundStyle(LoquaraColors.faint)
        }
        .padding(.vertical, 8)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ostatnia transkrypcja")
                    .font(.caption.weight(.medium))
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
                .font(.body)
                .foregroundStyle(LoquaraColors.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if controller.lastDurationMs > 0 || controller.lastDecodeMs > 0 {
                HStack(spacing: 8) {
                    speedChip("\(String(format: "%.1f", Double(controller.lastDurationMs) / 1000.0)) s")
                    speedChip("\(controller.lastDecodeMs) ms")
                    if let mult = controller.lastRealtimeMultiplier {
                        Text("\(mult)× RT")
                            .font(.caption2.weight(.semibold))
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
        .contentShape(Rectangle())
        .onTapGesture {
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
        }
    }

    private func speedChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(LoquaraColors.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(LoquaraColors.surfaceRaised, in: Capsule())
    }

    private var quickGuidesSection: some View {
        VStack(spacing: 10) {
            quickGuideCard(
                icon: "button.vertical.right.press.fill",
                title: "Przycisk Czynności (Action Button)",
                subtitle: "Przypisz „Loquara: Dyktowanie”, aby dyktować bez otwierania aplikacji."
            )
            quickGuideCard(
                icon: "keyboard.fill",
                title: "Klawiatura Loquara Voice",
                subtitle: "Włącz ją w Ustawieniach → Klawiatura, by wklejać tekst jednym dotknięciem."
            )
        }
    }

    private func quickGuideCard(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(LoquaraColors.accent)
                .frame(width: 28, height: 28)
                .background(LoquaraColors.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LoquaraColors.text)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(LoquaraColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .loquaraCard(padding: 13, cornerRadius: 14)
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
                            .font(.subheadline)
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
        VStack(alignment: .leading, spacing: 8) {
            Text(item.text)
                .font(.body)
                .foregroundStyle(LoquaraColors.text)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Text("\(String(format: "%.1f", Double(item.durationMs) / 1000.0)) s → \(item.decodeMs) ms")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(LoquaraColors.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(LoquaraColors.surfaceRaised, in: Capsule())

                if let mult = item.realtimeMultiplier {
                    Text("\(mult)× RT")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(LoquaraColors.success)
                }

                Spacer()

                if copiedId == item.id {
                    Text("Skopiowano ✓")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(LoquaraColors.success)
                } else {
                    Text(item.createdAt, style: .time)
                        .font(.caption2)
                        .foregroundStyle(LoquaraColors.faint)
                }
            }
        }
        .loquaraCard(padding: 14, cornerRadius: 14)
        .contentShape(Rectangle())
        .onTapGesture {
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
        }
    }
}

// MARK: - Słownik (Vocabulary)

private struct VocabularyTabView: View {
    @EnvironmentObject var controller: RecordingController
    @State private var newTerm = ""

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
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(LoquaraColors.text)
                            Text("Dodaj nazwy własne, akronimy i terminy branżowe. TinyASR wzmacnia je podczas dekodowania bez spowalniania.")
                                .font(.caption)
                                .foregroundStyle(LoquaraColors.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    .loquaraCard(padding: 13, cornerRadius: 14)
                    .padding(.horizontal, 16)

                    HStack(spacing: 10) {
                        TextField("Nowe słowo lub nazwa własna", text: $newTerm)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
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
                                .font(.subheadline.weight(.semibold))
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
                                .font(.subheadline)
                                .foregroundStyle(LoquaraColors.muted)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(controller.vocabulary, id: \.self) { term in
                                HStack {
                                    Text(term)
                                        .font(.body)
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
    }
}

// MARK: - Ustawienia (Settings)

private struct SettingsTabView: View {
    @EnvironmentObject var controller: RecordingController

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
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(LoquaraColors.text)
                                Text("Działa w 100% lokalnie na CPU iPhone'a z Silero VAD.")
                                    .font(.caption)
                                    .foregroundStyle(LoquaraColors.muted)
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
                                    Text(controller.isDownloading ? "Pobieranie…" : (controller.modelInstalled ? "Pobierz ponownie" : "Pobierz model"))
                                        .font(.subheadline.weight(.semibold))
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

                        // Instrukcja konfiguracji
                        VStack(alignment: .leading, spacing: 14) {
                            sectionHeader("Konfiguracja szybkiego dostępu")

                            setupStep(
                                number: "1",
                                title: "Action Button",
                                description: "Ustawienia → Przycisk czynności → Skrót → wybierz „Loquara: Dyktowanie”."
                            )
                            setupStep(
                                number: "2",
                                title: "Centrum sterowania (iOS 18)",
                                description: "Rozsuń Centrum sterowania → „+” → Dodaj kontrolkę → wybierz „Loquara”."
                            )
                            setupStep(
                                number: "3",
                                title: "Klawiatura Loquara Voice",
                                description: "Ustawienia → Ogólne → Klawiatura → Klawiatury → Dodaj „Loquara Voice” i włącz pełny dostęp."
                            )
                        }
                        .loquaraCard()

                        // Wersja & Sideloadly
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader("O aplikacji")
                            infoRow("Wersja", value: appVersion)
                            infoRow("Instalacja", value: "Sideloadly / AltStore")
                            infoRow("App Group", value: LoquaraShared.appGroupId)
                        }
                        .loquaraCard()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .navigationTitle("Ustawienia")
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
                .font(.caption.weight(.bold))
                .foregroundStyle(LoquaraColors.accentText)
                .frame(width: 22, height: 22)
                .background(LoquaraColors.accent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(LoquaraColors.text)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(LoquaraColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(LoquaraColors.muted)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(LoquaraColors.text)
        }
    }
}
