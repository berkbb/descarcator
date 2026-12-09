// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Geçici ölçüm dosyası (silinecek).
@Suite(.serialized) @MainActor struct ZPerfProbeTests {
    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let store: TestDefaults
        let root: URL
        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    static func makeSetup(fakeDisk: Bool = true) throws -> Setup {
        let store = try TestDefaults("DescarcatorZPerfProbe")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home/Library", isDirectory: true), withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.notifyOnFinish = false
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.sandboxHome = root.appendingPathComponent("home", isDirectory: true)
        model.notificationSink = { _ in }
        model.sleepGuard = FakeSleepGuard()
        model.powerProvider = { PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 80, isCharging: true) }
        if fakeDisk { model.diskProbe = FakeDiskProbe() }
        return Setup(model: model, settings: settings, store: store, root: root)
    }

    static func record(_ index: Int, root: URL, status: TransferStatus = .completed) -> TransferRecord {
        let engine: EngineKind = [.aria2, .aria2, .transmission, .rclone][index % 4]
        let id = TransferID(engine: engine, native: String(format: "probe-%06d-0123456789abcdef", index))
        let folder = root.appendingPathComponent("Downloads/f\(index % 20)").path
        var record = TransferRecord(id: id, name: "Some File Name \(index).iso", status: status,
                                    source: "https://example.org/path/to/some/file-\(index).iso?x=\(index)",
                                    directory: folder, localPath: folder + "/Some File Name \(index).iso",
                                    totalBytes: 1_000_000 + Int64(index), completedBytes: status == .completed ? 1_000_000 + Int64(index) : 500,
                                    addedAt: Date(timeIntervalSince1970: Double(1_790_000_000 + (index * 7919) % 100_000)),
                                    finishedAt: status == .completed ? Date(timeIntervalSince1970: 1_790_200_000) : nil,
                                    quarantined: true, notified: true, sawIncomplete: true,
                                    labels: index % 5 == 0 ? ["films"] : [])
        record.activeSeconds = 12.5
        return record
    }

    static func fill(_ model: AppModel, _ count: Int, root: URL, status: TransferStatus = .completed) {
        var records: [TransferID: TransferRecord] = [:]
        for index in 0..<count {
            let record = record(index, root: root, status: status)
            records[record.id] = record
        }
        model.records = records
    }

    static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// Ortanca ve yayılma (en az, en çok) milisaniye.
    @discardableResult
    static func measure(_ label: String, size: Int, reps: Int = 15, _ work: () throws -> Void) rethrows -> Double {
        var samples: [Double] = []
        let clock = ContinuousClock()
        for _ in 0..<reps {
            let start = clock.now
            try work()
            samples.append(ms(clock.now - start))
        }
        samples.sort()
        let median = samples[samples.count / 2]
        print(String(format: "PROBE %@ n=%d median=%.3f min=%.3f max=%.3f", label, size, median, samples[0], samples[samples.count - 1]))
        return median
    }

    @discardableResult
    static func measureAsync(_ label: String, size: Int, reps: Int = 15, _ work: () async throws -> Void) async rethrows -> Double {
        var samples: [Double] = []
        let clock = ContinuousClock()
        for _ in 0..<reps {
            let start = clock.now
            try await work()
            samples.append(ms(clock.now - start))
        }
        samples.sort()
        let median = samples[samples.count / 2]
        print(String(format: "PROBE %@ n=%d median=%.3f min=%.3f max=%.3f", label, size, median, samples[0], samples[samples.count - 1]))
        return median
    }

    // MARK: 1. Açılış

    @Test(.disabled()) func probeLaunch() throws {
        for size in [2_000, 10_000] {
            let setup = try Self.makeSetup()
            defer { setup.cleanUp() }
            let model = setup.model
            Self.fill(model, size, root: setup.root)
            model.recordsDirty = true
            model.saveRecords(force: true)
            let url = model.supportDirectory.appendingPathComponent("transfers.json")
            let bytes = (try? Data(contentsOf: url).count) ?? 0
            print("PROBE transfers.json n=\(size) bytes=\(bytes)")
            let store = TransferRecordStore(url: url)
            Self.measure("launch.store.load", size: size, reps: 7) { _ = store.load() }
            Self.measure("launch.readData", size: size, reps: 7) { _ = try? Data(contentsOf: url) }
            Self.measure("launch.loadRecords", size: size, reps: 7) { model.loadRecords() }
            Self.measure("launch.rebuildTransfers.first", size: size, reps: 7) {
                model.rebuildTransfers()
            }
            Self.measure("launch.loadPendingEngineRemovals", size: size, reps: 7) { model.loadPendingEngineRemovals() }
            Self.measure("launch.remeasurePausedAria2Bytes", size: size, reps: 7) { model.remeasurePausedAria2Bytes() }
            Self.measure("launch.loadRemovedForPutBack", size: size, reps: 7) { model.loadRemovedForPutBack() }
            Self.measure("launch.interruptedServerTransfers", size: size, reps: 7) { _ = model.interruptedServerTransfers() }
            Self.measure("launch.removeUnusedStagingFolders", size: size, reps: 7) { model.removeUnusedStagingFolders() }
            Self.measure("launch.removeUnusedKeptTorrents", size: size, reps: 7) { model.removeUnusedKeptTorrents() }
            Self.measure("launch.sweepShortcutFiles", size: size, reps: 7) { model.sweepShortcutFiles(atLaunch: true) }
            Self.measure("launch.pruneBeforeStates", size: size, reps: 7) { model.pruneBeforeStates() }
            Self.measure("launch.refreshShortcutParameters", size: size, reps: 7) { model.refreshShortcutParameters() }
            Self.measure("launch.loadStatistics", size: size, reps: 7) { model.loadStatistics() }
            // Geçmiş
            var entries: [TransferHistoryEntry] = []
            for index in 0..<size {
                entries.append(TransferHistoryEntry(transferID: "aria2:probe-\(index)", name: "Some File Name \(index).iso", kind: .link,
                                                    result: .completed, totalBytes: 1_000_000, completedBytes: 1_000_000,
                                                    startedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(index)),
                                                    endedAt: Date(timeIntervalSince1970: 1_790_000_100 + Double(index)), activeSeconds: 10,
                                                    host: "example.org", folder: "/Users/x/Downloads", path: "/Users/x/Downloads/Some File Name \(index).iso"))
            }
            model.transferHistory = entries
            model.historyDirty = true
            Self.measure("save.history", size: size, reps: 7) {
                model.historyDirty = true
                model.saveHistory(force: true)
            }
            Self.measure("launch.loadHistory", size: size, reps: 7) { model.loadHistory() }
            print("PROBE history kept n=\(size) entries=\(model.transferHistory.count)")
            Self.measure("save.statistics", size: size, reps: 7) {
                model.statisticsDirty = true
                model.saveStatistics(force: true)
            }
        }
        let clock = ContinuousClock()
        let start = clock.now
        let setup = try Self.makeSetup()
        print(String(format: "PROBE launch.settings+model.init n=0 once=%.3f", Self.ms(clock.now - start)))
        setup.cleanUp()
    }

    // MARK: 2. Kaydetme

    @Test(.disabled()) func probeSave() throws {
        for size in [500, 2_000, 8_000] {
            let setup = try Self.makeSetup()
            defer { setup.cleanUp() }
            let model = setup.model
            Self.fill(model, size, root: setup.root)
            Self.measure("save.saveRecords", size: size, reps: 9) {
                model.recordsDirty = true
                model.saveRecords(force: true)
            }
            let held = model.pausedForBattery, queueHeld = model.pausedForQueueHold
            var mapped: [TransferRecord] = []
            Self.measure("save.filterMap", size: size, reps: 9) {
                mapped = model.records.values.filter { !model.filePromiseTransfers.contains($0.id) }.map { record in
                    var record = record
                    record.pausedForBattery = held.contains(record.id)
                    record.pausedForQueueHold = queueHeld.contains(record.id)
                    return record
                }
            }
            var sorted: [TransferRecord] = []
            Self.measure("save.sortStructs", size: size, reps: 9) {
                sorted = mapped.sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
            }
            var viaKeys: [TransferRecord] = []
            Self.measure("save.sortKeys", size: size, reps: 9) {
                let order = mapped.indices.map { (addedAt: mapped[$0].addedAt, id: mapped[$0].id, index: $0) }
                    .sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
                viaKeys = order.map { mapped[$0.index] }
            }
            #expect(viaKeys == sorted)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var data = Data()
            Self.measure("save.encode", size: size, reps: 9) {
                data = (try? encoder.encode(TransferRecordStore.Envelope(version: 1, records: sorted))) ?? Data()
            }
            let url = setup.root.appendingPathComponent("probe-write.json")
            Self.measure("save.write", size: size, reps: 9) { try? PrivateFiles.write(data, to: url) }
        }
    }

    // MARK: 7. Boşta yenileme

    @Test(.disabled()) func probeIdleTick() async throws {
        for size in [500, 2_000, 8_000] {
            for fake in [true, false] {
                let setup = try Self.makeSetup(fakeDisk: fake)
                defer { setup.cleanUp() }
                let model = setup.model
                Self.fill(model, size, root: setup.root)
                model.rebuildTransfers()
                await model.refresh()
                let tag = fake ? "fakeDisk" : "realDisk"
                await Self.measureAsync("idle.refresh.\(tag)", size: size, reps: 11) { await model.refresh() }
                guard fake else { continue }
                Self.measure("idle.updateSpeedSchedule", size: size) { model.updateSpeedSchedule() }
                Self.measure("idle.refreshDiskMounts", size: size) { model.refreshDiskMounts() }
                Self.measure("idle.creditActiveTime", size: size) { model.creditActiveTime() }
                await Self.measureAsync("idle.refreshDisplayData", size: size) {
                    var live: [TransferID: Transfer] = [:]
                    await model.refreshDisplayData(live: &live, transmission: nil, rclone: nil)
                }
                Self.measure("idle.merge", size: size) { model.merge(live: [:], liveEngines: []) }
                await Self.measureAsync("idle.checkTrashedTorrentData", size: size) { await model.checkTrashedTorrentData() }
                await Self.measureAsync("idle.stopLinksTooLargeForDisk", size: size) {
                    var live: [TransferID: Transfer] = [:]
                    await model.stopLinksTooLargeForDisk(live: &live)
                }
                await Self.measureAsync("idle.checkDisks", size: size) { await model.checkDisks(live: [:]) }
                await Self.measureAsync("idle.forgetFailedAria2Results", size: size) { await model.forgetFailedAria2Results(live: [:]) }
                Self.measure("idle.rebuildTransfers", size: size) { model.rebuildTransfers() }
                Self.measure("idle.countTransferBytes", size: size) { model.countTransferBytes() }
                Self.measure("idle.checkPendingNames", size: size) { model.checkPendingNames(live: [:]) }
                Self.measure("idle.moveFinishedFromIncompleteFolder", size: size) { model.moveFinishedFromIncompleteFolder(live: [:]) }
                await Self.measureAsync("idle.reconcileSandboxGrants", size: size) { await model.reconcileSandboxGrants() }
                await Self.measureAsync("idle.refreshNetworkSettings", size: size) { await model.refreshNetworkSettings() }
                Self.measure("idle.updateBlocklistIfDue", size: size) { model.updateBlocklistIfDue() }
                await Self.measureAsync("idle.scheduleDueSyncRuns", size: size) { await model.scheduleDueSyncRuns() }
                Self.measure("idle.remindOverdueSyncPairs", size: size) { model.remindOverdueSyncPairs() }
                await Self.measureAsync("idle.updateSessions", size: size) { await model.updateSessions() }
                await Self.measureAsync("idle.refreshVolumes", size: size) { await model.refreshVolumes() }
                Self.measure("idle.saveRecords(clean)", size: size) { model.saveRecords() }
                Self.measure("idle.sweepShortcutFiles", size: size) { model.sweepShortcutFiles() }
                Self.measure("idle.updateActivity", size: size) { model.updateActivity() }
                Self.measure("idle.evaluateWhenDone", size: size) { model.evaluateWhenDone() }
                Self.measure("idle.updateUnmountWatch", size: size) { model.updateUnmountWatch() }
            }
        }
    }

    // MARK: 3. Görünümlerin model işi

    static func fillMixed(_ model: AppModel, _ count: Int, root: URL) -> [TransferID: Transfer] {
        var records: [TransferID: TransferRecord] = [:]
        var live: [TransferID: Transfer] = [:]
        let statuses: [TransferStatus] = [.completed, .completed, .completed, .paused, .downloading, .seeding, .queued, .failed]
        for index in 0..<count {
            let status = statuses[index % statuses.count]
            var record = record(index, root: root, status: status)
            if record.id.engine == .rclone, status == .seeding { record.status = .completed }
            records[record.id] = record
            if record.id.engine != .rclone, record.status != .completed {
                var transfer = record.transfer
                transfer.downloadSpeed = record.status == .downloading ? 123_456 : 0
                transfer.etaSeconds = record.status == .downloading ? 4_000 : nil
                transfer.connections = 12
                live[record.id] = transfer
            }
        }
        model.records = records
        return live
    }

    @Test func probeViewModelWork() throws {
        for size in [500, 2_000, 8_000] {
            let setup = try Self.makeSetup()
            defer { setup.cleanUp() }
            let model = setup.model
            let settings = setup.settings
            let live = Self.fillMixed(model, size, root: setup.root)
            model.rebuildTransfers(live: live)
            Self.measure("view.sidebar.7counts", size: size) { for filter in model.sidebarFilters { _ = model.count(for: filter) } }
            Self.measure("view.sidebar.filters", size: size) { _ = model.sidebarFilters }
            Self.measure("view.sidebar.allLabels", size: size) { _ = model.allLabels }
            Self.measure("view.sidebar.countForLabel", size: size) { _ = model.count(forLabel: "films") }
            Self.measure("view.activeCount", size: size) { _ = model.activeCount }
            Self.measure("view.combinedFraction", size: size) { _ = model.combinedFraction }
            Self.measure("view.speedTexts", size: size) { _ = model.speedTexts }
            Self.measure("view.lastWindowWork", size: size) { _ = model.lastWindowWork }
            Self.measure("view.visibleTransfers", size: size) { _ = model.visibleTransfers }
            Self.measure("view.updateActivity", size: size) { model.updateActivity() }
            Self.measure("view.menubar.activeFilter", size: size) { _ = model.transfers.filter { $0.status.isActive } }
            for selected in [0, 1, 500] {
                model.selection = Set(model.transfers.prefix(selected).map(\.id))
                let ids = model.selection
                let tag = "sel\(selected)"
                Self.measure("view.queueMenu.canMove4.\(tag)", size: size) {
                    for move in [QueueMove.top, .up, .down, .bottom] { _ = model.canMove(ids, move) }
                }
                Self.measure("view.selectedTransfers.\(tag)", size: size) { _ = model.selectedTransfers }
                Self.measure("view.itemLimitTargets.\(tag)", size: size) { _ = model.itemLimitTargets(ids) }
                Self.measure("view.labelsMenu.chosen.\(tag)", size: size) { _ = model.transfers.filter { ids.contains($0.id) } }
                Self.measure("view.commands.transferMenu.\(tag)", size: size) {
                    let selected = model.selectedTransfers
                    _ = selected.contains(where: AppModel.canResume)
                    _ = selected.contains(where: AppModel.canPause)
                    _ = selected.contains(where: AppModel.canResumeNow)
                    for move in [QueueMove.top, .up, .down, .bottom] { _ = model.canMove(ids, move) }
                    _ = model.transfers.filter { ids.contains($0.id) }
                    _ = model.allLabels
                    _ = model.allLabels
                    _ = model.itemLimitTargets(ids)
                    _ = model.transfers.contains { $0.status == .completed }
                    _ = model.clearableTransfers(in: model.currentFilter).isEmpty
                }
                Self.measure("view.toolbar.\(tag)", size: size) {
                    let selected = model.selectedTransfers
                    _ = selected.contains(where: AppModel.canResume)
                    _ = selected.contains(where: AppModel.canPause)
                    _ = selected.contains { $0.direction == .download }
                    _ = model.transfers.contains { $0.status == .completed }
                    _ = model.clearableTransfers(in: model.currentFilter).isEmpty
                }
            }
            model.selection = []
            Self.measure("view.clearable", size: size) { _ = model.clearableTransfers(in: .all).isEmpty }
            let id = model.transfers[size / 2].id
            Self.measure("view.detail.transfer(id)", size: size) { _ = model.transfer(id) }
            // Satır metinleri
            let row = model.transfers.first { $0.status == .downloading }!
            Self.measure("row.detailLine.x100", size: size, reps: 9) {
                for _ in 0..<100 {
                    var parts: [String] = []
                    parts.append(settings.t(.progressOf, settings.bytes(row.completedBytes), settings.bytes(row.totalBytes ?? 0)))
                    if let fraction = row.fraction { parts.append(settings.percent(fraction)) }
                    parts.append("↓ " + settings.speed(row.downloadSpeed))
                    parts.append(settings.t(.progressRemaining, settings.duration(seconds: row.etaSeconds ?? 0)))
                    parts.append(settings.t(.progressPeers, 12))
                    _ = parts.joined(separator: " · ")
                }
            }
            Self.measure("row.bytes.x100", size: size, reps: 9) { for _ in 0..<100 { _ = settings.bytes(123_456_789) } }
            Self.measure("row.t.x100", size: size, reps: 9) { for _ in 0..<100 { _ = settings.t(.statusFailed) } }
            Self.measure("row.tArgs.x100", size: size, reps: 9) { for _ in 0..<100 { _ = settings.t(.progressPeers, 12) } }
            Self.measure("row.percent.x100", size: size, reps: 9) { for _ in 0..<100 { _ = settings.percent(0.5) } }
            Self.measure("row.duration.x100", size: size, reps: 9) { for _ in 0..<100 { _ = settings.duration(seconds: 4000) } }
            Self.measure("row.locale.x100", size: size, reps: 9) { for _ in 0..<100 { _ = settings.locale } }
            Self.measure("row.rowActions.x100", size: size, reps: 9) { for _ in 0..<100 { _ = AppModel.rowActions(for: row) } }
            Self.measure("row.visibleName.x100", size: size, reps: 9) { for _ in 0..<100 { _ = OpenSafety.visibleName(row.name) } }
            Self.measure("row.icon.missing.x100", size: size, reps: 9) {
                for _ in 0..<100 { _ = row.localPath.map { FileIconCache.icon(forFile: $0.path) } }
            }
            // Etkin yenileme: canlı veriyle iki kez yeniden kurma
            Self.measure("tick.rebuildTransfers.live", size: size) { model.rebuildTransfers(live: live) }
        }
    }

    // MARK: İleti günlüğü

    @Test func probeMessageLog() {
        var lines: [EngineLogLine] = []
        for kind in EngineKind.allCases {
            let book = EngineLogBook(engine: kind)
            book.append((0..<5_000).map { "2026-12-09 10:00:00 [NOTICE] Download of file-\($0).iso from example.org complete with some detail text" },
                        date: Date(timeIntervalSince1970: 1_790_000_000))
            lines += book.snapshot()
        }
        var sorted: [EngineLogLine] = []
        Self.measure("log.reload.sort", size: lines.count) {
            sorted = lines.sorted { ($0.date, $0.engine.rawValue, $0.sequence) < ($1.date, $1.engine.rawValue, $1.sequence) }
        }
        Self.measure("log.matching.noQuery", size: lines.count) {
            var result: [EngineLogLine] = []
            for line in sorted.reversed() {
                result.append(line)
                if result.count == 2_001 { break }
            }
        }
        Self.measure("log.matching.query.fewHits", size: lines.count) {
            var result: [EngineLogLine] = []
            for line in sorted.reversed() {
                if !line.text.localizedStandardContains("file-4999") { continue }
                result.append(line)
                if result.count == 2_001 { break }
            }
        }
    }

    // MARK: 5. Disk boş alanı

    final class CountingProbe: DiskProbing, @unchecked Sendable {
        let base: any DiskProbing
        private let lock = NSLock()
        private var capacities: [String] = []
        init(_ base: any DiskProbing) { self.base = base }
        func take() -> [String] { lock.withLock { defer { capacities = [] }; return capacities } }
        func mounts() -> [MountEntry] { base.mounts() }
        func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?) { base.identity(ofVolumeAt: mountPath) }
        func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? {
            lock.withLock { capacities.append(mountPath) }
            return base.capacity(ofVolumeAt: mountPath)
        }
        func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? { base.ejectInfo(ofVolumeAt: mountPath) }
    }

    @Test func probeDiskCapacity() async throws {
        let real = SystemDiskProbe()
        Self.measure("disk.capacity.real(/)", size: 1, reps: 21) { _ = real.capacity(ofVolumeAt: "/") }
        Self.measure("disk.capacity.real(/System/Volumes/Data)", size: 1, reps: 21) { _ = real.capacity(ofVolumeAt: "/System/Volumes/Data") }
        Self.measure("disk.mounts.real", size: 1, reps: 21) { _ = real.mounts() }
        Self.measure("disk.identity.real(/)", size: 1, reps: 21) { _ = real.identity(ofVolumeAt: "/") }
        for (name, engine, status) in [("completedLinks", EngineKind.aria2, TransferStatus.completed), ("pausedLinks", .aria2, .paused),
                                       ("seedingTorrents", .transmission, .seeding), ("completedTorrents", .transmission, .completed),
                                       ("pausedTorrents", .transmission, .paused), ("downloadingLinks", .aria2, .downloading)] {
            let setup = try Self.makeSetup(fakeDisk: false)
            defer { setup.cleanUp() }
            let model = setup.model
            let probe = CountingProbe(real)
            model.diskProbe = probe
            var live: [TransferID: Transfer] = [:]
            for index in 0..<200 {
                let id = TransferID(engine: engine, native: "cap-\(index)")
                let record = TransferRecord(id: id, name: "f\(index)", status: status, directory: setup.root.appendingPathComponent("Downloads").path,
                                            totalBytes: 1_000, completedBytes: status == .completed || status == .seeding ? 1_000 : 10)
                model.records[id] = record
                live[id] = record.transfer
            }
            model.rebuildTransfers(live: live)
            model.refreshDiskMounts()
            _ = probe.take()
            await model.checkDisks(live: live)
            print("PROBE disk.capacityCalls.checkDisks \(name) calls=\(probe.take())")
            await model.refresh()
            print("PROBE disk.capacityCalls.refresh(noEngines) \(name) calls=\(probe.take())")
        }
    }

    // MARK: 8. Yalnızca büyüyen bellek

    static func collectionSizes(_ model: AppModel) -> [String: Int] {
        var sizes: [String: Int] = [:]
        for child in Mirror(reflecting: model).children {
            guard let label = child.label else { continue }
            let mirror = Mirror(reflecting: child.value)
            switch mirror.displayStyle {
            case .set, .dictionary, .collection: sizes[label] = mirror.children.count
            default: break
            }
        }
        return sizes
    }

    @Test func probeMemoryGrowth() async throws {
        let setup = try Self.makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        model.engineRemoval = { _ in }
        let before = Self.collectionSizes(model)
        for batch in 0..<10 {
            var live: [TransferID: Transfer] = [:]
            for index in 0..<1_000 {
                var record = Self.record(batch * 1_000 + index, root: setup.root, status: index % 2 == 0 ? .completed : .paused)
                record.directory = setup.root.appendingPathComponent("Downloads/f\(batch)-\(index % 50)").path
                model.records[record.id] = record
                if record.id.engine != .rclone { live[record.id] = record.transfer }
            }
            model.merge(live: live, liveEngines: [.aria2, .transmission])
            await model.refresh()
            model.selection = Set(model.transfers.prefix(10).map(\.id))
            model.requestRemove(Set(model.transfers.map(\.id)), trashData: false)
            for _ in 0..<400 where !model.records.isEmpty { try? await Task.sleep(for: .milliseconds(25)) }
            await model.refresh()
        }
        #expect(model.records.isEmpty)
        let after = Self.collectionSizes(model)
        for (label, count) in after.sorted(by: { $0.key < $1.key }) where count != (before[label] ?? 0) {
            print("PROBE memory \(label) before=\(before[label] ?? 0) after=\(count)")
        }
        print("PROBE memory iconCache paths=\(FileIconCache.cachedPathCount)")
    }
}
