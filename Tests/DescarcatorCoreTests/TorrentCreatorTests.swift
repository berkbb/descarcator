// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Torrent oluşturma (madde 5): transmission-create'in argümanları, izleyici ve yorumun sonradan eklenmesi, aracın kum
/// havuzu (çekirdeğe karşı) ve paketteki gerçek araçla uçtan uca oluşturma.
@Suite struct TorrentCreatorTests {
    static var tool: URL? {
        vendoredEngine(.transmission).map { $0.deletingLastPathComponent().appendingPathComponent("transmission-create") }
            .flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }

    /// İzleyici adresleri (parola anahtarı taşıyabilir) ve yorum komut satırına hiç yazılmaz.
    @Test func argumentsCarryNoTrackersOrComment() {
        let source = URL(fileURLWithPath: "/tmp/kaynak klasör")
        let creation = TorrentCreation(source: source, trackers: ["https://tracker.example/announce?passkey=GIZLI", " ", "ftp://x", "udp://u:1"],
                                       comment: "gizli yorum", isPrivate: true, pieceSizeKiB: 256)
        let arguments = creation.arguments(output: URL(fileURLWithPath: "/tmp/out.torrent"))
        #expect(arguments == ["-o", "/tmp/out.torrent", "-p", "-t", TorrentCreation.placeholderTracker, "-s", "256", source.path])
        #expect(!arguments.joined().contains("GIZLI") && !arguments.joined().contains("gizli yorum"))
        #expect(creation.cleanTrackers == ["https://tracker.example/announce?passkey=GIZLI", "udp://u:1"])
        #expect(creation.isValid)
        #expect(!TorrentCreation(source: source, isPrivate: true).isValid)
        #expect(TorrentCreation(source: source).arguments(output: URL(fileURLWithPath: "/o")) == ["-o", "/o", source.path])
        #expect(TorrentCreation.pieceSizesKiB.first == 16 && TorrentCreation.pieceSizesKiB.last == 16_384)
        #expect(TorrentCreator.progress(in: "Creating\nPiece 3/10 ...\rPiece 7/10 ...")! == (7, 10))
        #expect(TorrentCreator.progress(in: "WARNING: no trackers specified") == nil)
    }

    /// Üst düzey alanlar değişir, bilgi sözlüğü (ve özeti) bayt bayt aynı kalır.
    @Test func rewritingKeepsTheInfoHash() throws {
        let payload = pseudoRandomData(count: 40_000, seed: 9)
        let (torrent, hash) = TorrentFixture.makeMultiFile(name: "k", files: [("a", payload)], trackers: [TorrentCreation.placeholderTracker])
        let rewritten = try TorrentMetainfo.rewritingTopLevel(of: torrent, trackers: [["https://a/announce?passkey=1"], ["udp://b:2"]],
                                                              comment: "Açıklama")
        #expect(try TorrentMetainfo.parse(rewritten).infoHash == hash)
        let text = String(decoding: rewritten, as: UTF8.self)
        #expect(!text.contains("placeholder"))
        #expect(text.hasPrefix("d8:announce28:https://a/announce?passkey=113:announce-listll28:https://a/announce?passkey=1el9:udp://b:2ee"))
        #expect(text.contains("7:comment10:Açıklama") || text.contains("7:comment\(Data("Açıklama".utf8).count):Açıklama"))
        let bare = try TorrentMetainfo.rewritingTopLevel(of: torrent, trackers: [])
        #expect(!String(decoding: bare, as: UTF8.self).contains("announce"))
        #expect(try TorrentMetainfo.parse(bare).infoHash == hash)
        #expect(throws: TorrentMetainfo.ParseError.self) { try TorrentMetainfo.rewritingTopLevel(of: torrent + Data("x".utf8), trackers: []) }
    }

    /// Madde 504: göndermeden önceki değişiklik denetimi yalnızca torrente giren dosyalara bakar: dışarıda bırakılan
    /// korunan öğeler (ve altları) ile aracın okumadığı "." adları değişse de durum aynıdır; torrentteki dosya değişince değil.
    @Test func snapshotCoversOnlyTheFilesInTheTorrent() throws {
        let workspace = try Workspace("SourceSnapshot")
        let source = try workspace.mkdir("kaynak")
        let kept = try workspace.write("kaynak/alt/tutulan.txt", Data("tutulan\n".utf8))
        let protected = try workspace.write("kaynak/korunan/anahtar", Data("gizli\n".utf8))
        let link = try workspace.write("kaynak/alt/ikinci ad", Data("bağlantı\n".utf8))
        let finder = try workspace.write("kaynak/alt/.DS_Store", Data("x".utf8))
        let leftOut = ["korunan", "alt/ikinci ad"]
        let before = try #require(SourceSnapshot.take(source, leavingOut: leftOut))
        #expect(Set(before.entries.keys.map { ($0 as NSString).lastPathComponent }) == ["tutulan.txt"])

        try Data("değişti, daha uzun\n".utf8).write(to: protected)
        try Data("değişti, daha uzun\n".utf8).write(to: link)
        try Data("değişti, daha uzun\n".utf8).write(to: finder)
        try workspace.write("kaynak/korunan/yeni", Data("yeni".utf8))
        #expect(SourceSnapshot.take(source, leavingOut: leftOut) == before)
        #expect(SourceSnapshot.take(source) != SourceSnapshot.take(source, leavingOut: leftOut), "eskiden bunlar da sayılırdı")

        try Data("değişti, daha uzun\n".utf8).write(to: kept)
        #expect(SourceSnapshot.take(source, leavingOut: leftOut) != before)
    }

    private static func sandboxed(_ profile: URL, _ tool: String, _ arguments: [String]) async throws -> OneShot.Output {
        try await OneShot.run(EngineSandbox.launcher, arguments: ["-f", profile.path, tool] + arguments, timeout: 20)
    }

    /// Profil çekirdekte denendi: yalnızca seçilen öğe okunur (yanındaki dosya ve ev klasörü okunmaz), yalnızca hedef ve
    /// geçici kopyası yazılır, ağ kapalıdır, başka program çalışmaz.
    @Test(.enabled(if: EngineSandbox.isAvailable))
    func creatorProfileReadsOnlyTheChosenItemAndWritesOnlyTheTarget() async throws {
        let workspace = try Workspace("CreatorSandbox")
        let home = try workspace.mkdir("ev")
        try workspace.write("ev/gizli.txt", Data("ev\n".utf8))
        let chosen = try workspace.write("kaynak \"q\"/seçilen.txt", Data("seçilen\n".utf8))
        try workspace.write("kaynak \"q\"/yanındaki.txt", Data("yan\n".utf8))
        let folder = try workspace.mkdir("klasör")
        try workspace.write("klasör/alt/iç.txt", Data("iç\n".utf8))
        let staging = try workspace.mkdir("hazırlık")
        let target = staging.appendingPathComponent("çıktı.torrent")

        func profile(_ executable: String, source: URL) throws -> URL {
            let url = workspace.url("profiles/\(UUID().uuidString).sb")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(CreatorSandbox.profileText(executable: URL(fileURLWithPath: executable), source: source, output: target,
                                                home: home).utf8).write(to: url)
            return url
        }
        let catFile = try profile("/bin/cat", source: chosen)
        #expect(try await Self.sandboxed(catFile, "/bin/cat", [chosen.path]).text == "seçilen\n")
        #expect(try await Self.sandboxed(catFile, "/bin/cat", [chosen.deletingLastPathComponent().appendingPathComponent("yanındaki.txt").path]).exitCode != 0)
        #expect(try await Self.sandboxed(catFile, "/bin/cat", [home.appendingPathComponent("gizli.txt").path]).exitCode != 0)
        let catFolder = try profile("/bin/cat", source: folder)
        #expect(try await Self.sandboxed(catFolder, "/bin/cat", [folder.appendingPathComponent("alt/iç.txt").path]).text == "iç\n")
        #expect(try await Self.sandboxed(catFolder, "/bin/cat", [chosen.path]).exitCode != 0)

        let touch = try profile("/usr/bin/touch", source: folder)
        #expect(try await Self.sandboxed(touch, "/usr/bin/touch", [target.path]).exitCode == 0)
        #expect(try await Self.sandboxed(touch, "/usr/bin/touch", [target.path + ".tmp.Ab12Cd"]).exitCode == 0)
        #expect(try await Self.sandboxed(touch, "/usr/bin/touch", [staging.appendingPathComponent("başka.torrent").path]).exitCode != 0)
        #expect(try await Self.sandboxed(touch, "/usr/bin/touch", [folder.appendingPathComponent("yeni").path]).exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("yeni").path))
        let other = try await Self.sandboxed(touch, "/bin/ls", [folder.path])
        #expect(other.exitCode == 71 && other.text.contains("sandbox-exec: execvp()"), "\(other.text)")

        // Ağ kapalı: 127.0.0.1'de dinleyen bir kapıya nc bağlanamaz (kum havuzu olmadan bağlanır).
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: 0,
                                  sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 && listen(listener, 4) == 0
                && getsockname(listener, $0, &length) == 0 }
        }
        #expect(bound)
        let port = String(UInt16(bigEndian: address.sin_port))
        #expect(try await OneShot.run(URL(fileURLWithPath: "/usr/bin/nc"), arguments: ["-z", "-w", "2", "127.0.0.1", port], timeout: 20).exitCode == 0)
        let nc = try profile("/usr/bin/nc", source: folder)
        #expect(try await Self.sandboxed(nc, "/usr/bin/nc", ["-z", "-w", "2", "127.0.0.1", port]).exitCode != 0)
    }

    /// Paketteki transmission-create kendi kum havuzunda bir klasörden torrent oluşturur; izleyiciler ve yorum sonradan
    /// eklenir (özel torrentin yer tutucusu kalmaz, bilgi özeti değişmez), Transmission onu açar ve diskteki veriyi
    /// doğrulayıp gönderir.
    @Test(.enabled(if: tool != nil && vendoredEngine(.transmission) != nil && EngineSandbox.isAvailable))
    func bundledToolCreatesASeedableTorrentInItsSandbox() async throws {
        let workspace = try Workspace("CreatorLive")
        let first = pseudoRandomData(count: 200_000, seed: 21)
        let second = Data(String(repeating: "metin ", count: 3_000).utf8)
        try workspace.write("paylaş/Albüm/1.bin", first)
        try workspace.write("paylaş/Albüm/alt/2.txt", second)
        try workspace.write("paylaş/yanındaki-gizli.txt", Data("okunmamalı".utf8))
        let source = workspace.url("paylaş/Albüm")
        let creation = TorrentCreation(source: source, trackers: ["https://tracker.example/announce?passkey=GIZLI"], comment: "Deneme",
                                       isPrivate: true, pieceSizeKiB: 32)
        let progress = Counter()
        let data = try await TorrentCreator.create(creation, tool: try #require(Self.tool), staging: workspace.url("hazırlık"),
                                                   name: "Albüm.torrent",
                                                   sandbox: (profileDirectory: workspace.url("profiles"), home: workspace.url("ev"))) { _, _ in
            progress.increment()
        }
        let info = try TorrentMetainfo.parse(data)
        #expect(info.name == "Albüm" && info.isPrivate)
        #expect(Set(info.files.map(\.path)) == ["Albüm/1.bin", "Albüm/alt/2.txt"])
        #expect(info.totalSize == Int64(first.count + second.count))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("passkey=GIZLI") && text.contains("Deneme") && !text.contains("placeholder"))
        #expect(text.contains("12:piece lengthi32768e"))
        // Kum havuzu profili yazıldı (0600), argümanlarda izleyici yok.
        #expect(posixPermissions(workspace.url("profiles/transmission-create.sb")) == 0o600)

        let config = workspace.url("daemon")
        let service = TransmissionService(configDirectory: config)
        let settings = TransmissionConfiguration.Settings(peerPort: Int(LoopbackPort.free() ?? 51997), portForwarding: false,
                                                          dht: false, pex: false, lpd: false)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: workspace.url("paylaş"),
                                    settings: settings, sandbox: testSandbox(workspace), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            let added = try await client.add(metainfo: data, directory: workspace.url("paylaş"), paused: false)
            #expect(added.hash == info.infoHash)
            let seeding = await eventually { (try? await client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding }
            #expect(seeding)
            let detail = TransmissionMapper.detail(from: try #require(try await client.torrents(fields: TransmissionClient.detailFields,
                                                                                                 hashes: [added.hash]).first))
            #expect(detail.trackers.map(\.announce) == ["https://tracker.example/announce?passkey=GIZLI"])
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }

    /// Paketteki gerçek transmission-create, seçilen klasör ve hazırlık klasöründeki hedef için yazılmış profille: sahte
    /// ev klasöründeki `.ssh`'den (klasör ya da anahtar dosyası) torrent oluşturamaz, hedeften başka hiçbir yere (hazırlık
    /// klasöründe başka bir ada, seçilen klasörün içine, çalışma klasörüne) yazamaz; aynı profille izinli iş başarılıdır.
    @Test(.enabled(if: tool != nil && EngineSandbox.isAvailable))
    func bundledToolIsDeniedReadingSSHAndWritingElsewhere() async throws {
        let workspace = try Workspace("CreatorDenied")
        let tool = try #require(Self.tool)
        let home = try workspace.mkdir("ev")
        try workspace.write("ev/.ssh/id_ed25519", Data("-----BEGIN OPENSSH PRIVATE KEY-----\nsahte\n".utf8))
        try workspace.write("ev/Belgeler/rapor.txt", Data("rapor\n".utf8))
        try workspace.write("paylaş/a.bin", pseudoRandomData(count: 50_000, seed: 3))
        let chosen = workspace.url("paylaş")
        let staging = try workspace.mkdir("hazırlık")
        let target = staging.appendingPathComponent("paylaş.torrent")
        let profile = workspace.url("profil.sb")
        try Data(CreatorSandbox.profileText(executable: tool, source: chosen, output: target, home: home).utf8).write(to: profile)

        // Ev klasöründen okuma: .ssh klasörü, anahtar dosyası ve başka bir belge.
        for item in ["ev/.ssh", "ev/.ssh/id_ed25519", "ev/Belgeler"] {
            let result = try await Self.sandboxed(profile, tool.path, ["-o", target.path, workspace.url(item).path])
            #expect(result.exitCode != 0, "\(item): \(result.text)")
            #expect(!FileManager.default.fileExists(atPath: target.path), "\(item)")
        }
        // Hedeften başka bir yere yazma.
        let elsewhere = [staging.appendingPathComponent("başka.torrent"), chosen.appendingPathComponent("iç.torrent"),
                         workspace.url("kök.torrent"), home.appendingPathComponent("ev.torrent")]
        for output in elsewhere {
            let result = try await Self.sandboxed(profile, tool.path, ["-o", output.path, chosen.path])
            #expect(result.exitCode != 0, "\(output.path): \(result.text)")
            #expect(!FileManager.default.fileExists(atPath: output.path), "\(output.path)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty, "geçici kopya kalmaz")
        #expect(try FileManager.default.contentsOfDirectory(atPath: chosen.path) == ["a.bin"])
        // Aynı profille izinli iş.
        let allowed = try await Self.sandboxed(profile, tool.path, ["-o", target.path, chosen.path])
        #expect(allowed.exitCode == 0, "\(allowed.text)")
        let info = try TorrentMetainfo.parse(try Data(contentsOf: target))
        #expect(info.name == "paylaş" && info.files.map(\.path) == ["paylaş/a.bin"])
    }

    /// Okunamayan kaynak (kum havuzunun dışı değil, hiç yok) aracın kendi hatasıyla bildirilir; hiçbir dosya kalmaz.
    @Test(.enabled(if: tool != nil && EngineSandbox.isAvailable))
    func missingSourceReportsTheToolError() async throws {
        let workspace = try Workspace("CreatorMissing")
        await #expect(throws: TorrentCreatorError.self) {
            try await TorrentCreator.create(TorrentCreation(source: workspace.url("yok")), tool: try #require(Self.tool),
                                            staging: workspace.url("hazırlık"), name: "yok.torrent",
                                            sandbox: (profileDirectory: workspace.url("profiles"), home: workspace.url("ev")))
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: workspace.url("hazırlık").path)) == [])
    }

    /// Madde 92: okurken takılan ve SIGTERM'ü yok sayan bir araç iptalde süre dolunca SIGKILL ile durdurulur (eski kod
    /// yalnızca `terminate()` gönderip sonsuza dek beklerdi). Sahte araç SIGTERM'ü yok sayan tek bir `sleep` sürecidir.
    @Test func cancellingKillsACreatorThatIgnoresTerminate() async throws {
        let workspace = try Workspace("CreatorStuck")
        let tool = workspace.url("takilan-arac")
        let pidFile = workspace.url("pid")
        try Data("#!/bin/bash\ntrap '' TERM\necho $$ > '\(pidFile.path)'\nexec /bin/sleep 600\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        try Data("a".utf8).write(to: workspace.url("a.bin"))
        let task = Task {
            try await TorrentCreator.create(TorrentCreation(source: workspace.url("a.bin")), tool: tool, staging: workspace.url("hazırlık"),
                                            name: "a.torrent", sandbox: nil, gracePeriod: 1)
        }
        var pid: pid_t = 0
        for _ in 0..<100 where pid == 0 {
            try await Task.sleep(for: .milliseconds(50))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        }
        try #require(pid > 0)
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let started = Date()
        var gone = false
        for _ in 0..<200 where !gone {
            try await Task.sleep(for: .milliseconds(50))
            gone = kill(pid, 0) != 0
        }
        if !gone { kill(pid, SIGKILL) }
        #expect(gone, "SIGTERM'ü yok sayan araç iptalden sonra 10 sn içinde durmadı")
        #expect(Date().timeIntervalSince(started) >= 0.9, "önce SIGTERM, süre dolunca SIGKILL")
        await #expect(throws: TorrentCreatorError.cancelled) { try await task.value }
    }

    /// Aracın son satırı (ör. sandbox-exec profili uygulayamadı) kaybolmaz: çıktıyı tek okuyucu okur. Önceden boruyu hem
    /// `readabilityHandler` hem `readToEnd()` okuyordu; süreç bittikten sonra gelen satırı `readabilityHandler` alınca metinde
    /// yer almıyor, hata iletisiz kalıyor ve kum havuzu sorunu olarak tanınmıyordu. Satır burada süreç bittikten sonra
    /// yazılır (boruyu açık tutan alt süreç), böylece iki okuyucunun yarışı her turda yaşanır.
    @Test func theLastLineOfAToolIsNeverLostBetweenTwoReaders() async throws {
        let shell = URL(fileURLWithPath: "/bin/sh")
        let script = "(sleep 0.2; echo 'sandbox-exec: sahte profil hatası' >&2) & exit 71"
        for round in 0..<10 {
            do {
                _ = try await TorrentCreator.run(shell, arguments: ["-c", script]) { _, _ in }
                Issue.record("the tool failed, so run must throw (round \(round))")
            } catch EngineError.sandboxFailed(let message) {
                #expect(message == "sandbox-exec: sahte profil hatası", "round \(round)")
            } catch {
                Issue.record("round \(round): \(error)")
            }
        }
    }
}
