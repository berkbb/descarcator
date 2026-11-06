// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// Bitmiş indirmenin özet penceresi (madde 124): SHA-256 açılınca hesaplanır (ana aktörün dışında, pencere kapanınca
/// durur), kopyalanır; yapıştırılan değer Bağlantı Ekle'nin özet alanı gibi okunur ve karşılaştırılır. SHA-512
/// yapıştırılırsa SHA-512 de hesaplanır. Sabit genişliklidir; özet sarılır.
struct FileChecksumSheet: View {
    let request: FileChecksumRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var states: [ExpectedChecksum.Algorithm: FileChecksumState] = [:]
    @State private var pasted = ""

    static let width: CGFloat = 520

    var body: some View {
        let name = request.url.lastPathComponent
        let digests = states.compactMapValues { if case .done(let digest) = $0 { digest } else { nil } }
        let compared = FileChecksum.compare(pasted, fileName: name, digests: digests)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "number")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.checksumTitle)).font(.headline)
                    Text(OpenSafety.visibleName(name))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(OpenSafety.visibleName(request.url.path))
                }
            }
            digestRow(.sha256)
            if states[.sha512] != nil { digestRow(.sha512) }
            HStack(alignment: .firstTextBaseline) {
                Text(settings.t(.checksumCompare))
                    .foregroundStyle(.secondary)
                TextField(settings.t(.checksumComparePrompt), text: $pasted, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .lineLimit(1...3)
                    .autocorrectionDisabled()
                    .accessibilityLabel(settings.t(.checksumCompare))
                    .accessibilityIdentifier("descarcator.checksum.compare")
            }
            .font(.callout)
            comparison(compared.comparison)
            HStack {
                Spacer()
                Button(settings.t(.buttonClose)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("descarcator.checksum.close")
            }
        }
        .padding(20)
        .frame(width: Self.width)
        .task { await compute(.sha256) }
        .task(id: compared.needs) {
            if let needed = compared.needs, states[needed] == nil { await compute(needed) }
        }
    }

    private func compute(_ algorithm: ExpectedChecksum.Algorithm) async {
        states[algorithm] = .computing
        let result = await AppModel.computeChecksum(request.url, algorithm: algorithm)
        guard !Task.isCancelled else { return }
        states[algorithm] = result
    }

    @ViewBuilder
    private func digestRow(_ algorithm: ExpectedChecksum.Algorithm) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(algorithm.displayName)
                .font(.subheadline.weight(.semibold))
            switch states[algorithm] ?? .computing {
            case .computing:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(settings.t(.infoComputing)).foregroundStyle(.secondary)
                }
                .font(.callout)
            case .done(let digest):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(digest)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("descarcator.checksum.value")
                    Button(settings.t(.checksumCopy), systemImage: "doc.on.doc") { model.copyChecksum(digest) }
                        .controlSize(.small)
                        .accessibilityIdentifier("descarcator.checksum.copy")
                }
            case .failed(let failure):
                Label(settings.t(failure == .notAFile ? .checksumNotAFile : .checksumUnreadable), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }
        }
    }

    @ViewBuilder
    private func comparison(_ value: FileChecksum.Comparison) -> some View {
        let shown: (text: String, symbol: String, color: Color)? = switch value {
        case .empty: nil
        case .matches(let algorithm): (settings.t(.checksumMatches, algorithm.displayName), "checkmark.seal.fill", .green)
        case .differs(let algorithm): (settings.t(.checksumDiffers, algorithm.displayName), "xmark.octagon.fill", .red)
        case .invalid(let problem):
            switch problem {
            case .notAChecksum, .needsOneLink: (settings.t(.addLinksChecksumInvalid), "exclamationmark.triangle", .orange)
            case .weakAlgorithm(let name): (settings.t(.addLinksChecksumWeak, name), "exclamationmark.triangle", .orange)
            case .ambiguous: (settings.t(.addLinksChecksumAmbiguous), "exclamationmark.triangle", .orange)
            }
        }
        if let shown {
            Label(shown.text, systemImage: shown.symbol)
                .font(.callout)
                .foregroundStyle(shown.color)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("descarcator.checksum.result")
        }
    }
}
