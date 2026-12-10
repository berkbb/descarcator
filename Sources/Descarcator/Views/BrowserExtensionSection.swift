// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Ayarlar › Genel › Tarayıcı eklentisi (madde 8): Chrome ve Edge eklentisinin klasörünü destek klasörüne kopyalayıp (ya da
/// daha eski bir kopyayı yenileyip) Finder'da gösteren düğme, kısa kurulum adımları, Safari eklentisini açma adımları ve son
/// durum (sürüm ve klasör). Bütün metinler sarılır; durum satırı en çok üç satırdır, uzun yol orta yerinden kısalır ve tamamı
/// `.help`'tedir.
struct BrowserExtensionSection: View {
    let model: AppModel
    let settings: AppSettings
    /// Düzen testleri false verir: satırlar gruplu `Form` yerine çerçevesiz bir `VStack`'te, doğal genişlikleriyle ölçülür.
    var inForm = true

    var body: some View {
        if inForm {
            Section(settings.t(.settingsBrowserExtension)) { rows }
        } else {
            VStack(alignment: .leading, spacing: 8) { rows }
        }
    }

    @ViewBuilder private var rows: some View {
        LabeledContent {
            Button(settings.t(.settingsBrowserExtensionShow)) { model.showBrowserExtension() }
                .accessibilityIdentifier("descarcator.settings.browserExtension")
        } label: {
            Text(settings.t(.settingsBrowserExtensionTitle))
            Text(settings.t(.settingsBrowserExtensionNote))
        }
        // Seçilebilir: chrome://extensions adresi kopyalanıp tarayıcıya yapıştırılabilir.
        Text(settings.t(.settingsBrowserExtensionSteps))
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .accessibilityIdentifier("descarcator.settings.browserExtension.steps")
        // Safari eklentisi (madde 8) paketin içindedir (Contents/PlugIns/DescarcatorSafari.appex): klasör yok, yalnızca
        // Safari'de açma adımları.
        Text(settings.t(.settingsBrowserExtensionSafari))
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .accessibilityIdentifier("descarcator.settings.browserExtension.safari")
        statusRow(model.browserExtensionState, folder: model.browserExtensionFolder, identifier: "descarcator.settings.browserExtension.status")
        // Firefox eklentisi: aynı dosyalar kendi klasöründe; Firefox imzasız eklentiyi yalnızca geçici olarak yükler.
        LabeledContent {
            Button(settings.t(.settingsBrowserExtensionShow)) { model.showFirefoxExtension() }
                .accessibilityLabel(settings.t(.settingsBrowserExtensionFirefoxShow))
                .accessibilityIdentifier("descarcator.settings.browserExtension.firefox")
        } label: {
            Text(settings.t(.settingsBrowserExtensionFirefoxTitle))
        }
        Text(settings.t(.settingsBrowserExtensionFirefoxSteps))
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .accessibilityIdentifier("descarcator.settings.browserExtension.firefox.steps")
        statusRow(model.firefoxExtensionState, folder: model.firefoxExtensionFolder,
                  identifier: "descarcator.settings.browserExtension.firefox.status")
    }

    @ViewBuilder private func statusRow(_ state: BrowserExtensionState?, folder: URL, identifier: String) -> some View {
        if let status = Self.status(state, folder: folder, settings: settings) {
            Label(status.text, systemImage: status.symbol)
                .font(.caption)
                .foregroundStyle(status.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(status.help)
                .accessibilityIdentifier(identifier)
        }
    }

    /// Durum satırının metni, simgesi ve açıklaması; henüz bir şey yapılmadıysa nil.
    static func status(_ state: BrowserExtensionState?, folder: URL, settings: AppSettings)
        -> (text: String, symbol: String, isProblem: Bool, help: String)? {
        let path = OpenSafety.visibleName(folder.path)
        switch state {
        case nil:
            return nil
        case .ready(.updated(_, let version)):
            let text = settings.t(.settingsBrowserExtensionUpdated, version, path)
            return (text, "arrow.clockwise.circle", false, text)
        case .ready(let outcome):
            let text = settings.t(.settingsBrowserExtensionReady, outcome.version, path)
            return (text, "checkmark.circle", false, text)
        case .failed(let message):
            let text = settings.t(.settingsBrowserExtensionFailed, OpenSafety.visibleName(message))
            return (text, "exclamationmark.triangle", true, text)
        case .missing:
            let text = settings.t(.settingsBrowserExtensionMissing)
            return (text, "exclamationmark.triangle", true, text)
        }
    }
}
