// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 461: uygulama günlerce açık kalır (gönderirken); motorları yeniden başlatır, günlükleri döndürür, Hızlı Bakış
/// önbelleği oluşturur. Bunlar art arda yapılır ve sürecin açık tanımlayıcı sayısı (`/dev/fd` girdileri) önce ve sonra
/// karşılaştırılır (Arhivar'ın `enduranceStagingLifecycleCycles`'ı gibi). Paralel testler sayıyı bozmasın diye ölçüm ayrı
/// bir süreçte (çıkış testi) yapılır; artan tanımlayıcılar `fcntl(F_GETPATH)` ya da türüyle yazılır.
@Suite struct DescriptorLeakTests {
    @Test func restartsRotationsAndPreviewCachesLeaveTheDescriptorCountFlat() async throws {
        let workspace = try Workspace("fd-leak")
        let root = workspace.root.path
        let aria2 = vendoredEngine(.aria2)?.path ?? ""
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [root = root as String, aria2 = aria2 as String] in
            let code = await DescriptorProbe.run(root: URL(fileURLWithPath: root, isDirectory: true),
                                                 aria2: aria2.isEmpty ? nil : URL(fileURLWithPath: aria2))
            exit(code)
        }
        // Başarısız bir çıkış testi çocuğun çıktısını kaybeder (domain wiki, follow-up 145): çocuk sayıları ve artan
        // tanımlayıcıları yazıp 0 ile çıkar, karar burada verilir.
        let report = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let counts = DescriptorProbe.counts(in: report)
        #expect(counts != nil, "\(report)")
        if let counts { #expect(counts.after - counts.before <= DescriptorProbe.tolerance, "\(report)") }
        // Ölçüm: `DESCARCATOR_FD_REPORT=1` sayıları test çıktısına yazar.
        if ProcessInfo.processInfo.environment["DESCARCATOR_FD_REPORT"] == "1" { print(report) }
        withExtendedLifetime(workspace) {}
    }
}

/// Alt süreçte çalışan ölçüm.
enum DescriptorProbe {
    /// Ölçülen döngü sayıları (ısınma turundan sonra): ham motor süreci (her motorun `EngineProcess`'i), gerçek aria2'nin
    /// yeniden başlatılması (kum havuzunda, RPC ile, ayrıntılı günlükle; her biri yaklaşık 1 sn), günlük dönüşü ve Hızlı
    /// Bakış önbelleği.
    static let processCycles = 30
    static let aria2Cycles = 5
    static let rotationCycles = 30
    static let previewCycles = 30
    /// Sistem çerçevelerinin tembel açtıkları için küçük bir pay.
    static let tolerance = 3

    /// Uygulamadaki gibi tek bir aria2 servisi: her `start` önce öncekini durdurur.
    struct Engine {
        let service: Aria2Service
        let executable: URL
        let downloads: URL
        let setup: SandboxSetup
        let logs: URL
    }

    static func run(root: URL, aria2: URL?) async -> Int32 {
        // Askıda kalırsa süreç yine biter.
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { _exit(97) }
        let engine = aria2.map { executable in
            let folder = root.appendingPathComponent("aria2", isDirectory: true)
            let downloads = folder.appendingPathComponent("downloads", isDirectory: true)
            return Engine(service: Aria2Service(stateDirectory: folder.appendingPathComponent("state", isDirectory: true)),
                          executable: executable, downloads: downloads,
                          setup: SandboxSetup(profileDirectory: folder.appendingPathComponent("sandbox-profiles"),
                                              home: folder.appendingPathComponent("home"), privateFolders: [],
                                              writableFolders: [downloads], readableItems: [], launcher: EngineSandbox.launcher),
                          logs: folder.appendingPathComponent("logs", isDirectory: true))
        }
        // Isınma: her işlem bir kez (tembel açılan sistem tanımlayıcıları ölçüme girmesin).
        guard await cycle(0, root: root, engine: engine) else { return 0 }
        let before = openDescriptors()
        for index in 1...max(processCycles, aria2Cycles, rotationCycles, previewCycles) {
            guard await cycle(index, root: root, engine: engine) else { return 0 }
        }
        // Okuyucu iş parçacıkları süreç bitince EOF'u biraz sonra görür.
        var after = openDescriptors()
        for _ in 0..<40 where after.count > before.count {
            try? await Task.sleep(for: .milliseconds(50))
            after = openDescriptors()
        }
        let grown = after.subtracting(before).sorted().map(describe)
        print("descriptors before \(before.count) after \(after.count) cycles process \(processCycles) aria2 \(engine == nil ? 0 : aria2Cycles) "
              + "rotation \(rotationCycles) preview \(previewCycles)")
        // Sayı aynıyken numaralar değişebilir (her süreç yeni borular açar, eskileri kapanır); yalnızca artış yazılır.
        if after.count > before.count { print("new: \(grown.joined(separator: ", "))") }
        return 0
    }

    /// "descriptors before <n> after <m> …" satırındaki sayılar (satır yoksa ölçüm yapılamadı).
    static func counts(in report: String) -> (before: Int, after: Int)? {
        guard let line = report.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("descriptors before ") }) else { return nil }
        let words = line.split(separator: " ")
        guard words.count >= 5, words[3] == "after", let before = Int(words[2]), let after = Int(words[4]) else { return nil }
        return (before, after)
    }

    static func cycle(_ index: Int, root: URL, engine: Engine?) async -> Bool {
        do {
            if index <= processCycles { try await engineProcessCycle() }
            if index <= aria2Cycles, let engine { try await aria2Restart(engine) }
            if index <= rotationCycles { rotation(index, root: root) }
            if index <= previewCycles { try previewCache(index, root: root) }
            return true
        } catch {
            print("cycle \(index): \(error)")
            return false
        }
    }

    /// Her motorun süreci: borular, okuyucu iş parçacıkları, `ChildProcessGuard` kaydı, SIGTERM ile durdurma.
    static func engineProcessCycle() async throws {
        let process = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                    arguments: ["-c", "echo ready; echo warn >&2; exec sleep 30"],
                                    environment: EngineProcess.baseEnvironment(), logBook: EngineLogBook(engine: .aria2))
        try process.start()
        for _ in 0..<100 where !process.outputTail.contains("ready") { try await Task.sleep(for: .milliseconds(10)) }
        await process.terminate(gracePeriod: 2)
    }

    /// Gerçek aria2: kum havuzunda yeniden başlar, RPC'si yanıt verir, ayrıntılı çıktısı dönen dosyaya yazılır, durur.
    static func aria2Restart(_ engine: Engine) async throws {
        let book = EngineLogBook(engine: .aria2)
        book.setFile(RotatingLogFile(directory: engine.logs, name: "aria2", maxFileBytes: 1_024, archives: 2, reservedBytes: 0))
        _ = try await engine.service.start(executable: engine.executable, downloadDirectory: engine.downloads,
                                           settings: Aria2Configuration.Settings(), sandbox: engine.setup,
                                           logging: EngineLogging(verbose: true, book: book), onExit: { _ in })
        guard await engine.service.client != nil else { throw EngineError.notFound(.aria2) }
        await engine.service.stop()
        book.setFile(nil)
    }

    /// Ayrıntılı günlük: dosyalar dolup döner, sonra defterden ayrılıp kapanır (ayrıntılı günlük kapatılınca olduğu gibi).
    static func rotation(_ index: Int, root: URL) {
        let book = EngineLogBook(engine: .transmission)
        book.setFile(RotatingLogFile(directory: root.appendingPathComponent("logs"), name: "transmission", maxFileBytes: 1_024,
                                     archives: 2, folderCap: 8_192, reservedBytes: 0))
        for line in 0..<40 { book.append(["cycle \(index) line \(line) " + String(repeating: "x", count: 100)]) }
        book.setFile(nil)
    }

    /// Hızlı Bakış önbelleği (`AppModel.quickLook`'un adımları): 0700 klasör, dosya, karantina, silme.
    static func previewCache(_ index: Int, root: URL) throws {
        let cache = root.appendingPathComponent("quicklook", isDirectory: true)
        try PrivateFiles.directory(cache)
        let folder = try PrivateFiles.directory(cache.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let file = folder.appendingPathComponent("önizleme \(index).txt")
        try Data("Descarcator \(index)\n".utf8).write(to: file)
        _ = DownloadQuarantine.apply(to: file, agent: "Descarcator", origin: nil)
        try FileManager.default.removeItem(at: folder)
    }

    /// Açık tanımlayıcılar: `/dev/fd` girdileri, listelemenin kendi tanımlayıcısı hariç.
    static func openDescriptors() -> Set<Int32> {
        guard let directory = opendir("/dev/fd") else { return [] }
        defer { closedir(directory) }
        let own = dirfd(directory)
        var result: Set<Int32> = []
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if let fd = Int32(name), fd != own { result.insert(fd) }
        }
        return result
    }

    static func describe(_ fd: Int32) -> String {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if fcntl(fd, F_GETPATH, &path) == 0 {
            return "\(fd) " + String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return "\(fd) closed" }
        switch info.st_mode & S_IFMT {
        case S_IFIFO: return "\(fd) pipe"
        case S_IFSOCK: return "\(fd) socket"
        case S_IFCHR: return "\(fd) device"
        default: return "\(fd) mode \(String(info.st_mode, radix: 8))"
        }
    }
}
