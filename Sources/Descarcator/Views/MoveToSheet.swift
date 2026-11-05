// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import SwiftUI

/// "Taşı…": aynı bağlantıda hedef klasör seçilir (klasörlerde gezinilir), öğeler sunucuda taşınır. Hedefte aynı adlı öğe
/// varsa o öğe taşınmaz ve nedeni gösterilir; hiçbir şeyin üzerine yazılmaz.
struct MoveToSheet: View {
    let request: MoveRequest
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetScreenHeight) private var screenHeight
    @State private var path: String
    @State private var folders: [RemoteEntry]?
    @State private var error: String?
    @State private var isWorking = false

    /// Sayfada klasör listesinin dışında kalan bölümler için ayrılan yükseklik.
    static let chromeHeight: CGFloat = 280
    static let listHeight: CGFloat = 260

    init(request: MoveRequest) {
        self.request = request
        _path = State(initialValue: RemotePath.normalized(request.startPath))
    }

    private var canMoveHere: Bool { request.entries.contains { AppModel.canMove($0, to: path) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.moveTitle)).font(.headline)
                    Text(request.entries.count == 1 ? OpenSafety.visibleName(request.entries[0].name) : settings.t(.moveItems, request.entries.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            RemoteFolderPicker(remote: request.remote, path: $path, folders: folders, error: error,
                               height: min(Self.listHeight, SheetHeight.limit(screenHeight: screenHeight, chrome: Self.chromeHeight)),
                               identifier: "descarcator.move.folders") { folder in
                // Taşınan klasörün içine taşınamaz.
                request.entries.contains { $0.isDirectory && RemotePath.normalized($0.path) == RemotePath.normalized(folder.path) }
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .lineLimit(5)
            }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button(settings.t(.buttonCancel), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(settings.t(.moveHere)) { move() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!canMoveHere || isWorking || model.engineStates[.rclone]?.isRunning != true)
                    .accessibilityIdentifier("descarcator.move.here")
            }
        }
        .padding(20)
        .frame(width: 520)
        .task(id: path) { await load() }
    }

    private func load() async {
        folders = nil
        error = nil
        do {
            folders = try await model.folders(in: path, for: request)
        } catch {
            folders = []
            self.error = settings.engineError(error)
        }
    }

    private func move() {
        isWorking = true
        error = nil
        let target = path
        Task {
            let failures = await model.move(request, to: target)
            isWorking = false
            if failures.isEmpty { dismiss() } else { error = failures.joined(separator: "\n") }
        }
    }
}
