// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 84: başka bir Mac'e taşınan ayarlar (kuyruk, hız ve hız takvimi, ağ). Etiketler ve indirme klasörü kuralları
/// ayrı listelerdir. Anahtarlar UserDefaults anahtarlarıyla aynıdır (`AppSettings.storedKeys`); hiçbiri
/// `SettingsTransfer.neverExported` listesinde değildir.
extension AppSettings {
    enum PortableField {
        case bool(ReferenceWritableKeyPath<AppSettings, Bool>)
        case integer(ReferenceWritableKeyPath<AppSettings, Int>, ClosedRange<Int>)
        case decimal(ReferenceWritableKeyPath<AppSettings, Double>, ClosedRange<Double>)
        case folder(ReferenceWritableKeyPath<AppSettings, URL>)
        case encryption

        var kind: SettingsTransfer.Kind {
            switch self {
            case .bool: .bool
            case .integer(_, let range): .integer(range)
            case .decimal(_, let range): .decimal(range)
            case .folder: .folder
            case .encryption: .integer(0...2)
            }
        }
    }

    static let portableFields: [String: PortableField] = [
        // Kuyruk
        "downloadDirectory": .folder(\.downloadDirectory),
        "maxActiveDownloads": .integer(\.maxActiveDownloads, activeDownloadRange),
        "startAddedTorrents": .bool(\.startAddedTorrents),
        "seedRatioEnabled": .bool(\.seedRatioEnabled),
        "seedRatioLimit": .decimal(\.seedRatioLimit, 0.1...100),
        "idleSeedingEnabled": .bool(\.idleSeedingEnabled),
        "idleSeedingMinutes": .integer(\.idleSeedingMinutes, TransmissionConfiguration.Settings.idleRange),
        "removeFinishedSeeding": .bool(\.removeFinishedSeeding),
        "seedQueueEnabled": .bool(\.seedQueueEnabled),
        "seedQueueSize": .integer(\.seedQueueSize, TransmissionConfiguration.Settings.queueRange),
        "stalledQueueEnabled": .bool(\.stalledQueueEnabled),
        "stalledMinutes": .integer(\.stalledMinutes, TransmissionConfiguration.Settings.stalledRange),
        "folderRulesEnabled": .bool(\.folderRulesEnabled),
        // Hız ve hız takvimi
        "downloadLimitKB": .integer(\.downloadLimitKB, speedLimitRange),
        "uploadLimitKB": .integer(\.uploadLimitKB, speedLimitRange),
        "altDownloadLimitKB": .integer(\.altDownloadLimitKB, AlternativeSpeed.limitRange),
        "altUploadLimitKB": .integer(\.altUploadLimitKB, AlternativeSpeed.limitRange),
        "altSpeedScheduled": .bool(\.altSpeedScheduled),
        "altSpeedDays": .integer(\.altSpeedDays, 0...SpeedSchedule.everyDay),
        "altSpeedStart": .integer(\.altSpeedStart, SpeedSchedule.minuteRange),
        "altSpeedEnd": .integer(\.altSpeedEnd, SpeedSchedule.minuteRange),
        // Ağ
        "connectionsPerServer": .integer(\.connectionsPerServer, connectionsRange),
        "peerPort": .integer(\.peerPort, peerPortRange),
        "peerPortRandomOnStart": .bool(\.peerPortRandomOnStart),
        "portForwarding": .bool(\.portForwarding),
        "dht": .bool(\.dht),
        "pex": .bool(\.pex),
        "lpd": .bool(\.lpd),
        "utpEnabled": .bool(\.utpEnabled),
        "encryption": .encryption,
        "peerLimitGlobal": .integer(\.peerLimitGlobal, TransmissionConfiguration.Settings.peerLimitGlobalRange),
        "peerLimitPerTorrent": .integer(\.peerLimitPerTorrent, TransmissionConfiguration.Settings.peerLimitPerTorrentRange),
        "blocklistEnabled": .bool(\.blocklistEnabled),
        "blocklistWeekly": .bool(\.blocklistWeekly),
        "useSystemProxy": .bool(\.useSystemProxy),
        "aria2ConnectTimeout": .integer(\.aria2ConnectTimeout, Aria2Timeouts.connectTimeoutRange),
        "aria2Timeout": .integer(\.aria2Timeout, Aria2Timeouts.timeoutRange),
        "aria2MaxTries": .integer(\.aria2MaxTries, Aria2Timeouts.maxTriesRange),
        "aria2RetryWait": .integer(\.aria2RetryWait, Aria2Timeouts.retryWaitRange),
        "rcloneConnectTimeout": .integer(\.rcloneConnectTimeout, RcloneTimeouts.connectTimeoutRange),
        "rcloneTimeout": .integer(\.rcloneTimeout, RcloneTimeouts.timeoutRange),
        "rcloneRetries": .integer(\.rcloneRetries, RcloneTimeouts.retriesRange),
        "rcloneLowLevelRetries": .integer(\.rcloneLowLevelRetries, RcloneTimeouts.lowLevelRetriesRange),
        "rcloneRetrySleep": .integer(\.rcloneRetrySleep, RcloneTimeouts.retrySleepRange),
    ]

    static var portableSchema: [String: SettingsTransfer.Kind] { portableFields.mapValues(\.kind) }

    /// Taşınabilir ayarların şimdiki değerleri.
    var portableValues: [String: SettingsTransfer.Value] {
        Self.portableFields.mapValues { field in
            switch field {
            case .bool(let path): .bool(self[keyPath: path])
            case .integer(let path, _): .number(Double(self[keyPath: path]))
            case .decimal(let path, _): .number(self[keyPath: path])
            case .folder(let path): .text(self[keyPath: path].path)
            case .encryption: .number(Double(encryption.rawValue))
            }
        }
    }

    /// Denetlenmiş değerleri yazar (`SettingsTransfer.read` aralıkları zaten denetledi; yine de sınırlanır).
    func applyPortable(_ values: [String: SettingsTransfer.Value]) {
        for (key, value) in values {
            switch (Self.portableFields[key], value) {
            case (.bool(let path)?, .bool(let flag)): self[keyPath: path] = flag
            case (.integer(let path, let range)?, .number(let number)):
                self[keyPath: path] = min(max(Int(number), range.lowerBound), range.upperBound)
            case (.decimal(let path, let range)?, .number(let number)): self[keyPath: path] = min(max(number, range.lowerBound), range.upperBound)
            case (.folder(let path)?, .text(let folder)) where folder.hasPrefix("/"):
                self[keyPath: path] = URL(fileURLWithPath: folder, isDirectory: true)
            case (.encryption?, .number(let number)):
                if let mode = TransmissionConfiguration.Encryption(rawValue: Int(number)) { encryption = mode }
            default: continue
            }
        }
    }
}
