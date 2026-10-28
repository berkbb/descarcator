// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - Bitiş işleri (madde 24)

/// "İndirme bitince yerel veriyi doğrula" (varsayılan kapalı) ve bitiş sesi (varsayılan kapalı; bildirimin sesi). Doğrulama
/// yalnızca bu oturumda veri indirilmiş aktarımlarda (`sawIncomplete`), indirmelerde ve klasör eşitlemesi olmayan rclone
/// aktarımlarında yapılır; her motorun gerçekten yapabildiği yapılır (`TransferVerification`). Bozuk veri bulunursa
/// bildirilir; Transmission bozuk parçaları kendisi yeniden indirir ve torrent yeniden bitince bir kez daha doğrulanır.
extension AppModel {
    /// Bir aktarımın en çok doğrulanma sayısı (ilk bitiş ve onarımdan sonraki bitiş).
    static let maxVerificationAttempts = 2

    func shouldVerify(_ record: TransferRecord) -> Bool {
        guard record.direction == .download, record.sawIncomplete, record.rclone?.sync == nil,
              record.verificationAttempts < Self.maxVerificationAttempts, verificationTasks[record.id] == nil else { return false }
        guard let previous = record.verification else { return true }
        return previous.isDamaged
    }

    /// Doğrulamayı başlatır (kayıt çağıranın; merge onu yazar).
    func startVerification(_ record: inout TransferRecord) {
        record.verificationAttempts += 1
        guard record.id.engine != .aria2 else {
            // aria2'nin düz indirmesinde karşılaştırılacak özet yoktur: yapılmış gibi gösterilmez.
            record.verification = .unavailable
            return
        }
        record.verification = .running
        let id = record.id
        verificationTasks[id] = Task { [weak self] in await self?.runVerification(id) }
    }

    private func runVerification(_ id: TransferID) async {
        defer { verificationTasks[id] = nil }
        let result: TransferVerification
        do {
            switch id.engine {
            case .transmission:
                guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
                guard let left = try await client.verifyAndWait(id.native) else { return }
                result = left == 0 ? .piecesMatched : .damagedBytes(left)
            case .rclone:
                guard let spec = records[id]?.rclone else { return }
                guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
                if spec.isDirectory {
                    result = try await client.verifyFolder(source: spec.srcFs, local: URL(fileURLWithPath: spec.dstFs, isDirectory: true))
                } else {
                    let local = URL(fileURLWithPath: spec.dstFs, isDirectory: true).appendingPathComponent(spec.dstRemote ?? "")
                    result = try await client.verifyFile(sourceFs: spec.srcFs, path: spec.srcRemote ?? "", local: local)
                }
            case .aria2:
                result = .unavailable
            }
        } catch is CancellationError {
            return
        } catch {
            result = .failed(settings.engineError(error))
        }
        guard records[id] != nil else { return }
        records[id]?.verification = result
        recordsDirty = true
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) }))
        saveRecords(force: true)
        if result.isDamaged, let record = records[id] {
            notify(title: settings.t(.notifyVerifyFailedTitle), body: OpenSafety.visibleName(record.name), id: id, sound: true)
        }
    }

    /// Testler: süren doğrulamalar biter.
    func waitForVerifications() async {
        while let task = verificationTasks.values.first { await task.value }
    }

    /// Satırda ve Ayrıntılar'da gösterilen sonuç.
    func verificationText(_ verification: TransferVerification) -> String {
        switch verification {
        case .running: settings.t(.verificationRunning)
        case .piecesMatched: settings.t(.verificationPieces)
        case .checksumMatched(let type): settings.t(.verificationChecksum, type.uppercased())
        case .sizesMatched: settings.t(.verificationSizes)
        case .damagedBytes(let bytes): settings.t(.verificationDamagedBytes, settings.bytes(bytes))
        case .damagedFiles(let count): settings.t(.verificationDamagedFiles, count)
        case .unavailable: settings.t(.verificationUnavailable)
        case .failed(let message): settings.t(.verificationFailed, OpenSafety.visibleName(message))
        case .expectedChecksumMatched(let type): settings.t(.verificationExpectedMatched, type.uppercased())
        case .expectedChecksumMismatch(let type): settings.t(.verificationExpectedMismatch, type.uppercased())
        }
    }
}
