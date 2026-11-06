// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Ayarlar › Kısayollar (madde 121, Arhivar ve Copiator'dan): menü komutlarının kısayolları kaydedilir (Esc vazgeçer,
/// ⌘, ⌥ ya da ⌃ gerekir), çakışma çakışan komutun adıyla söylenir. Madde 241: kısayolu olmayan menü komutları da listelenir
/// ve kısayol alabilir; ⌫ komutu kısayolsuz bırakır, satırdaki ok varsayılana (varsayılanı yoksa kısayolsuzluğa) döndürür.
/// Sabit kısayollar (macOS'in komutları ve Hızlı Bakış'ın Boşluk'u) ve Kestirmeler/Siri eylemleri yalnızca listelenir.
struct ShortcutSettings: View {
    @Environment(AppSettings.self) private var settings
    @State private var recording: ShortcutAction?
    @State private var monitor: Any?
    @State private var warning: String?

    /// - Parameters: Düzen testlerinin başlangıç durumu: kaydedilen komut (izleyicisiz) ve uyarı.
    init(recording: ShortcutAction? = nil, warning: String? = nil) {
        _recording = State(initialValue: recording)
        _warning = State(initialValue: warning)
    }

    /// Kestirmeler ve Siri eylemleri (madde 6, `AppIntents.swift`); klavye kısayolları Kestirmeler uygulamasında verilir.
    static let intentTitles: [LKey] = [.intentAddLinkTitle, .intentPauseAllTitle, .intentResumeAllTitle]

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in row(action) }
            } header: {
                Text(settings.t(.shortcutsCommands))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(settings.t(.shortcutsRecordHelp))
                    if let warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("descarcator.settings.shortcutWarning")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section {
                Button(settings.t(.shortcutsResetAll)) {
                    stopRecording()
                    settings.shortcutBindings.resetAll()
                }
                .disabled(settings.shortcutBindings.isAllDefault)
                .accessibilityIdentifier("descarcator.settings.shortcutsResetAll")
            }
            Section {
                ForEach(FixedShortcut.allCases) { fixed in
                    LabeledContent {
                        ShortcutKeys(text: fixed == .quickLook ? settings.t(.shortcutKeySpace) : fixed.shortcut.displayString)
                    } label: {
                        Text(settings.t(fixed.titleKey))
                        if !fixed.isSystem { Text(settings.t(.shortcutsFixedAppNote)) }
                    }
                    .accessibilityIdentifier("descarcator.settings.fixedShortcut.\(fixed.rawValue)")
                }
            } header: {
                Text(settings.t(.shortcutsFixed))
            } footer: {
                Text(settings.t(.shortcutsFixedNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(Self.intentTitles, id: \.self) { title in
                    Label(settings.t(title), systemImage: "square.2.layers.3d")
                        .accessibilityIdentifier("descarcator.settings.shortcutIntent.\(title.rawValue)")
                }
            } header: {
                Text(settings.t(.shortcutsIntents))
            } footer: {
                Text(settings.t(.shortcutsIntentsNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onDisappear { stopRecording() }
    }

    private func row(_ action: ShortcutAction) -> some View {
        let current = settings.shortcutBindings.shortcut(for: action)?.displayString ?? settings.t(.shortcutsNone)
        let defaultText = action.defaultShortcut?.displayString ?? settings.t(.shortcutsNone)
        let isRecording = recording == action
        return LabeledContent {
            HStack(spacing: 6) {
                if !settings.shortcutBindings.isDefault(action), !isRecording {
                    Button {
                        settings.shortcutBindings.reset(action)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help(settings.t(.shortcutsResetOne, defaultText))
                    .accessibilityLabel(settings.t(.shortcutsResetOne, defaultText))
                    .accessibilityIdentifier("descarcator.settings.shortcutReset.\(action.rawValue)")
                }
                Button {
                    if isRecording { stopRecording() } else { startRecording(action) }
                } label: {
                    ShortcutKeys(text: isRecording ? settings.t(.shortcutsRecordPrompt) : current, isActive: isRecording)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(settings.t(action.titleKey))
                .accessibilityValue(isRecording ? settings.t(.shortcutsRecordPrompt) : current)
                .accessibilityHint(settings.t(.shortcutsRecordHelp))
                .accessibilityIdentifier("descarcator.settings.shortcut.\(action.rawValue)")
            }
        } label: {
            Text(settings.t(action.titleKey))
        }
    }

    private func startRecording(_ action: ShortcutAction) {
        stopRecording()
        warning = nil
        recording = action
        ShortcutRecorder.isActive = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Kayıt sürerken tuş hiçbir menüye ya da görünüme gitmez (⌘Q da yalnızca uyarı verir).
            record(event, for: action)
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if monitor != nil { ShortcutRecorder.isActive = false }
        monitor = nil
        recording = nil
    }

    private func record(_ event: NSEvent, for action: ShortcutAction) {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        if event.keyCode == 53, flags.isEmpty {
            warning = nil
            stopRecording()
            return
        }
        if event.keyCode == KeyboardShortcutData.SpecialKey.delete.keyCode, flags.isEmpty {
            // Madde 241: ⌫ komutu kısayolsuz bırakır (varsayılan satırdaki okla geri gelir).
            warning = nil
            settings.shortcutBindings.set(nil, for: action)
            stopRecording()
            return
        }
        let candidate = KeyboardShortcutData(event: event)
        switch candidate.map({ settings.shortcutBindings.check($0, for: action) }) ?? .needsModifier {
        case .accepted:
            if let candidate { settings.shortcutBindings.set(candidate, for: action) }
            warning = nil
            stopRecording()
        case .needsModifier:
            NSSound.beep()
            warning = settings.t(.shortcutsNeedsModifier)
        case .clashes(let owner):
            NSSound.beep()
            warning = settings.t(.shortcutsClash, candidate?.displayString ?? "", settings.t(owner.titleKey))
        }
    }
}

/// Bir kısayol kaydediliyor mu (madde 242): ⌘Q'nun basılı tutma izleyicisi (`QuitHoldController`) kayıt sürerken ⌘Q'yu
/// kaydediciye bırakır; kaydedici onu da yutar ve yalnızca çakışma uyarısı görünür.
@MainActor enum ShortcutRecorder {
    static var isActive = false
}

/// Kısayolun tuşları, kayıtta vurgulu.
private struct ShortcutKeys: View {
    let text: String
    var isActive = false

    var body: some View {
        Text(text)
            .font(.body.monospaced())
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isActive ? Color.accentColor.opacity(0.15) : Color(nsColor: .quaternaryLabelColor).opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(isActive ? Color.accentColor : .clear, lineWidth: 1.5))
            .fixedSize()
    }
}
