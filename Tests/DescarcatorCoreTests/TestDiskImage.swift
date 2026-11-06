// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Testlerin küçük disk görüntüsü (madde 67): geçici klasörde `hdiutil create` ile oluşturulur, benzersiz bir adla
/// `-nobrowse` bağlanır (Finder ve Spotlight görmez) ve `detach` ile çıkarılır. Yalnızca bu görüntünün bağlama noktası
/// çıkarılır; başka hiçbir birime dokunulmaz. `cleanUp` (ve `deinit`) görüntü hâlâ bağlıysa zorla çıkarır: test yarıda
/// kalsa da bağlı görüntü kalmaz.
final class TestDiskImage: @unchecked Sendable {
    let image: URL
    let name: String
    /// Bağlıyken bağlama noktası (`/Volumes/<ad>`); çıkarılınca nil.
    private(set) var mountPoint: URL?
    private(set) var device: String?

    static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")

    /// - Parameter megabytes: Görüntünün boyutu (APFS; 20 MB'ta yaklaşık 19 MB boş).
    init(in folder: URL, megabytes: Int = 20, fileSystem: String = "APFS") throws {
        name = "DescTest-\(UUID().uuidString.prefix(8))"
        image = folder.appendingPathComponent("\(name).dmg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // FAT ve exFAT birim adları en çok 11 ve 15 karakterdir (`AppTestDiskImage` gibi); bağlama noktası plist'ten okunur.
        let volume = fileSystem.hasSuffix("APFS") ? name : "DF" + name.suffix(8)
        _ = try Self.run(["create", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", volume, "-layout", "NONE", image.path])
        try attach()
    }

    deinit { cleanUp() }

    /// Görüntüyü bağlar ve bağlama noktasını okur (`-plist`).
    func attach() throws {
        let output = try Self.run(["attach", "-nobrowse", "-noautoopen", "-plist", image.path])
        guard let plist = try PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mounted = entities.first(where: { $0["mount-point"] != nil }),
              let point = mounted["mount-point"] as? String else { throw CocoaError(.fileReadUnknown) }
        mountPoint = URL(fileURLWithPath: point, isDirectory: true)
        device = entities.compactMap { $0["dev-entry"] as? String }.min { $0.count < $1.count }
    }

    /// Görüntüyü çıkarır. `force`: açık dosyalar olsa da (kablonun çekilmesi gibi).
    /// - Returns: Çıkarıldı mı (meşgulken zorlanmayan çıkarma başarısız olur).
    @discardableResult
    func detach(force: Bool = false) -> Bool {
        guard let target = device ?? mountPoint?.path else { return true }
        let done = (try? Self.run(["detach", target] + (force ? ["-force"] : []))) != nil
        if done || !FileManager.default.fileExists(atPath: mountPoint?.path ?? "/nonexistent") {
            mountPoint = nil
            device = nil
            return true
        }
        return false
    }

    /// Bağlıysa zorla çıkarır, görüntü dosyasını siler.
    func cleanUp() {
        if mountPoint != nil { detach(force: true) }
        try? FileManager.default.removeItem(at: image)
    }

    /// Birimin boş alanı (bayt; APFS görüntüsünde "önemli kullanım" değeri 0'dır, `volumeAvailableCapacity`).
    var available: Int64? { mountPoint.flatMap { DiskSpace.capacity(atMountPath: $0.path)?.available } }

    /// Birimi `leaving` bayt kalana kadar doldurur (dolgu dosyası birimin kökündeki `fill` klasöründe).
    func fill(leaving bytes: Int64) throws {
        guard let mountPoint, let free = available else { return }
        let folder = mountPoint.appendingPathComponent("fill", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = max(0, free - bytes)
        let url = folder.appendingPathComponent("filler-\(UUID().uuidString.prefix(6)).bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let chunk = Data(count: 1 << 20)
        var written: Int64 = 0
        // APFS'nin kendi üst verisi de yer kaplar: bildirilen boş alanın tamamı yazılamayabilir. Disk daha erken dolarsa
        // dolgu orada durur (birim yine dolu sayılır).
        while written < size {
            let part = chunk.prefix(Int(min(Int64(chunk.count), size - written)))
            do { try handle.write(contentsOf: part) } catch { break }
            written += Int64(part.count)
        }
        try? handle.synchronize()
    }

    /// Dolgu dosyalarını siler (yer açılır).
    func emptyFill() {
        guard let mountPoint else { return }
        let folder = mountPoint.appendingPathComponent("fill", isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = hdiutil
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    /// Bu sınamaların bağladığı ve hâlâ bağlı görüntüler (`hdiutil info`): sonunda hiçbiri kalmamalı.
    static func attachedTestImages() -> [String] {
        guard let data = try? run(["info", "-plist"]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return [] }
        return images.compactMap { $0["image-path"] as? String }.filter { ($0 as NSString).lastPathComponent.hasPrefix("DescTest-") }
    }
}
