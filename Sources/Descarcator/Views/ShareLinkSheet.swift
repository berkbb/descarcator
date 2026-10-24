// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import SwiftUI

/// Paylaşım bağlantısı sayfası (`operations/publiclink`). İmzalı bağlantılarda (S3, B2, Azure) süre seçilir ve gerçek
/// bitiş zamanı bağlantıdan okunur; diğer hizmetler öğeyi herkese açık paylaşır, bağlantı süresizdir. Bağlantı yalnızca
/// "Bağlantı Oluştur"a basınca oluşturulur ve panoya kopyalanır.
struct ShareLinkSheet: View {
    let request: ShareLinkRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var expiry: ShareLinkExpiry = .day
    @State private var link: RemoteShareLink?
    @State private var isWorking = false
    @State private var error: String?

    init(request: ShareLinkRequest) {
        self.request = request
        _link = State(initialValue: request.preview)
    }

    private var signed: Bool { RemoteShareLink.signsLinks(type: request.remote.type) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.shareLinkTitle)).font(.headline)
                    Text(OpenSafety.visibleName(request.entry.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Label(settings.t(signed ? .shareLinkSignedNote : .shareLinkPublicNote), systemImage: signed ? "signature" : "globe")
                .font(.caption)
                .foregroundStyle(.secondary)
            if signed {
                Picker(settings.t(.shareLinkExpiry), selection: $expiry) {
                    Text(settings.t(.shareLinkHour)).tag(ShareLinkExpiry.hour)
                    Text(settings.t(.shareLinkDay)).tag(ShareLinkExpiry.day)
                    Text(settings.t(.shareLinkWeek)).tag(ShareLinkExpiry.week)
                }
                .pickerStyle(.segmented)
                .disabled(link != nil || isWorking)
            }
            if let link {
                VStack(alignment: .leading, spacing: 6) {
                    Text(link.url.absoluteString)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(4)
                        .truncationMode(.middle)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
                        .accessibilityIdentifier("descarcator.shareLink.url")
                    Label(settings.t(.shareLinkCopied), systemImage: "doc.on.clipboard")
                        .font(.caption)
                    Text(link.expires.map { settings.t(.shareLinkExpires, settings.date($0)) } ?? settings.t(.shareLinkNoExpiry))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button(settings.t(.buttonClose), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let link {
                    Button(settings.t(.shareLinkCopy)) { model.copyText(link.url.absoluteString) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                } else {
                    Button(settings.t(.shareLinkCreate)) { create() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                        .disabled(isWorking || model.engineStates[.rclone]?.isRunning != true)
                        .accessibilityIdentifier("descarcator.shareLink.create")
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func create() {
        error = nil
        isWorking = true
        Task {
            do {
                link = try await model.createShareLink(request, expiry: signed ? expiry : nil)
            } catch {
                self.error = settings.engineError(error)
            }
            isWorking = false
        }
    }
}
