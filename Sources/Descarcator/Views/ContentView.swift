// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            ZStack {
                switch model.sidebarSelection {
                case .remote:
                    RemoteBrowserView()
                case .filter:
                    // Karşılama ekranı yalnızca "Tümü"nde: başka bir süzgeç seçilince onun boş hâli gösterilir.
                    if model.transferListEmptyState == .welcome {
                        WelcomeView()
                            .transition(.opacity)
                    } else {
                        TransferListView()
                            .transition(.opacity)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: model.transferListEmptyState == .welcome)
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
            // Ayrıntılar aktarımlara aittir; uzak dosya tarayıcısında gösterilmez.
            .inspector(isPresented: Binding(get: { model.isInspectorVisible && !model.isBrowsingRemote },
                                            set: { model.isInspectorVisible = $0 })) {
                TransferDetailView()
                    .inspectorColumnWidth(min: 270, ideal: 320, max: 460)
            }
        }
        .navigationTitle(settings.t(.appName))
        .navigationSubtitle(subtitle)
        .toolbar { toolbarContent }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: Text(settings.t(.searchPrompt)))
        .dropDestination(for: URL.self) { urls, _ in
            if case .remote = model.sidebarSelection {
                model.requestUpload(urls.filter(\.isFileURL))
            } else {
                model.handleDrop(urls)
            }
            return !urls.isEmpty
        } isTargeted: { model.isDropTargeted = $0 }
        .onPasteCommand(of: [.url, .plainText]) { providers in
            Task { @MainActor in
                let text = await PasteReader.text(from: providers)
                if !text.isEmpty { model.beginAddLinks(text) }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast: toast)
                    .padding(.bottom, 44)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: model.toast)
        .sheet(item: $model.addLinksRequest) { AddLinksSheet(request: $0) }
        .sheet(item: $model.newConnectionRequest) { NewConnectionSheet(request: $0) }
        .onChange(of: model.sidebarSelection) { _, selection in
            if case .remote(let name) = selection { model.selectRemote(name) }
            model.sidebarSelectionChanged()
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { alert in
            if let actionTitle = alert.actionTitle, let action = alert.action {
                Button(actionTitle, role: alert.isDestructive ? .destructive : nil, action: action)
                if let secondaryTitle = alert.secondaryTitle, let secondaryAction = alert.secondaryAction {
                    Button(secondaryTitle, role: alert.secondaryIsDestructive ? .destructive : nil, action: secondaryAction)
                }
                Button(alert.cancelTitle ?? settings.t(.buttonCancel), role: .cancel) { alert.cancelAction?() }
            } else {
                Button(settings.t(.buttonOK)) {}
            }
        } message: { alert in
            Text(alert.message)
        }
    }

    private var subtitle: String {
        if case .remote(let name) = model.sidebarSelection { return OpenSafety.visibleName(name) }
        let active = model.activeCount
        return active > 0 ? settings.t(.subtitleActive, active) : ""
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        let selected = model.selectedTransfers
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.beginAddLinks()
            } label: {
                Label(settings.t(.toolbarAddLinks), systemImage: "link.badge.plus")
            }
            .help(settings.t(.menuAddLinks))
            .accessibilityIdentifier("descarcator.toolbar.addLinks")

            Button {
                TorrentPanels.chooseTorrents(model: model, settings: settings)
            } label: {
                Label(settings.t(.toolbarOpenTorrent), systemImage: "doc.badge.plus")
            }
            .help(settings.t(.menuOpenTorrent))

            Button {
                model.beginNewConnection()
            } label: {
                Label(settings.t(.toolbarNewConnection), systemImage: "server.rack")
            }
            .help(settings.t(.menuNewConnection))
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.resume(model.selection)
            } label: {
                Label(settings.t(.toolbarResume), systemImage: "play.fill")
            }
            .help(settings.t(.menuResume))
            .disabled(!selected.contains(where: AppModel.canResume))

            Button {
                model.pause(model.selection)
            } label: {
                Label(settings.t(.toolbarPause), systemImage: "pause.fill")
            }
            .help(settings.t(.menuPause))
            .disabled(!selected.contains(where: AppModel.canPause))

            Menu {
                Button(settings.t(.menuRemove), systemImage: "minus.circle") { model.requestRemove(model.selection, trashData: false) }
                    .disabled(selected.isEmpty)
                Button(settings.t(.menuRemoveAndTrash), systemImage: "trash", role: .destructive) {
                    model.requestRemove(model.selection, trashData: true)
                }
                .disabled(!selected.contains { $0.direction == .download })
                Divider()
                Button(settings.t(.menuRemoveCompleted), systemImage: "checkmark.circle") { model.removeCompleted() }
                    .disabled(!model.transfers.contains { $0.status == .completed })
                ClearListButton(model: model, settings: settings)
            } label: {
                Label(settings.t(.toolbarRemove), systemImage: "trash")
            }
            .help(settings.t(.toolbarRemove))
            .accessibilityIdentifier("descarcator.toolbar.remove")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.toggleInspector()
            } label: {
                Label(settings.t(.toolbarInspector), systemImage: "sidebar.trailing")
            }
            .help(settings.t(.menuInspector))
        }
    }
}

/// Pencerenin altındaki şerit: toplam indirme ve gönderme hızı (Transmission'daki gibi).
struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 14) {
            Label(settings.speed(model.totalDownloadSpeed), systemImage: "arrow.down")
                .help(settings.t(.statusBarDownload))
            Label(settings.speed(model.totalUploadSpeed), systemImage: "arrow.up")
                .help(settings.t(.statusBarUpload))
            Spacer()
            ForEach(EngineKind.allCases) { kind in
                EngineDot(kind: kind, state: model.engineStates[kind] ?? .stopped, settings: settings)
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// Motor durumu: yeşil çalışıyor, turuncu başlıyor, kırmızı durdu.
struct EngineDot: View {
    let kind: EngineKind
    let state: EngineState
    let settings: AppSettings
    var showsName = true

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            if showsName { Text(kind.displayName) }
        }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(help)
    }

    private var color: Color {
        switch state {
        case .running: .green
        case .starting: .orange
        case .stopped, .failed: .red
        }
    }

    private var help: String {
        switch state {
        case .running(let version): settings.t(.engineRunning, kind.displayName, version)
        case .starting: settings.t(.engineStarting, kind.displayName)
        case .stopped: settings.t(.engineStopped, kind.displayName)
        case .failed(let message): settings.t(.engineFailed, kind.displayName) + "\n" + message
        }
    }
}

struct ToastView: View {
    let toast: Toast
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.systemImage)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(toast.message)
                .lineLimit(2)
            if let url = toast.revealURL {
                Button(settings.t(.buttonShowInFinder)) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Yapıştırılan metin ya da bağlantılar.
enum PasteReader {
    static func text(from providers: [NSItemProvider]) async -> String {
        var lines: [String] = []
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self), let url = try? await provider.loadURL() {
                lines.append(url.isFileURL ? url.path : url.absoluteString)
            } else if provider.canLoadObject(ofClass: String.self), let text = try? await provider.loadString() {
                lines.append(text)
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension NSItemProvider {
    func loadURL() async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: url) }
            }
        }
    }

    func loadString() async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadObject(ofClass: String.self) { text, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: text) }
            }
        }
    }
}
