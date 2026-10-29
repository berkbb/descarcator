// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 135, 2. bölüm: sahte bir motor (küçük bir C programı) GERÇEK `EngineSandbox` / `SandboxLaunch` profiliyle (ve
/// transmission-create için `CreatorSandbox` ile) çalıştırılır ve kum havuzundan kaçmayı dener; her denemenin reddedildiği,
/// yalnızca kendi klasörlerine ve verilen indirme klasörüne yazabildiği doğrulanır (AGENTS değişmez 14).
///
/// Güvenlik önce gelir:
/// - Kum havuzunun kişisel verileri korunan ev klasörü çalışma alanındaki SAHTE bir klasördür (`testSandbox`): gerçek
///   `~/.ssh`, `~/Library` ya da anahtar zincirleri hiç okunmaz; kişisel veri "sızıntısı" denemeleri sahte dosyalaradır.
/// - Gerçek sistem konumlarına (`/Applications`, `/opt`, `/usr/local`) yalnızca BENZERSİZ, yeni bir adla yazmak denenir; yazma
///   başarılı olursa (kum havuzu kaçırmış demektir) oluşan dosya hemen silinir ve test başarısız sayılır. Var olan hiçbir öğeye
///   dokunulmaz.
/// - Hiçbir şey root olarak çalıştırılmaz; sahte motorun çalıştırmayı denediği programlar (/bin/sh…) kum havuzunda reddedilir,
///   reddedilmese de girdisi kapalı olduğundan hemen çıkar.
@Suite(.serialized) struct EngineSandboxEscapeTests {
    static var available: Bool { EngineSandbox.isAvailable && FileManager.default.fileExists(atPath: "/usr/bin/xcrun") }

    /// Sahte motoru derler: her argüman "<eylem>:<hedef>"; her denemenin sonucunu ("ok" ya da "denied") satır satır yazar.
    static func compileDecoy(into workspace: Workspace) async throws -> URL {
        let source = try workspace.write("decoy.c", Data(Self.decoySource.utf8))
        let binary = workspace.url("decoy")
        let result = try await OneShot.run(URL(fileURLWithPath: "/usr/bin/xcrun"),
                                           arguments: ["clang", "-O0", "-o", binary.path, source.path], timeout: 120)
        try #require(result.exitCode == 0, "decoy derlenemedi: \(result.text)")
        return binary
    }

    /// Sahte motoru profille çalıştırır ve "<eylem> <hedef>" → "ok"/"denied" eşlemesini döndürür.
    static func run(decoy: URL, profile: URL, attempts: [String], timeout: TimeInterval = 30) async throws -> [String: Bool] {
        let output = try await OneShot.run(EngineSandbox.launcher, arguments: ["-f", profile.path, decoy.path] + attempts, timeout: timeout)
        #expect(!output.text.contains("sandbox-exec:"), "profil uygulanamadı: \(output.text)")
        var results: [String: Bool] = [:]
        for line in output.text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            results["\(fields[0]) \(fields[1])"] = fields[2] == "ok"
        }
        return results
    }

    /// Gerçek sistem konumuna sızmaya çalışan bir dosya ASLA oluşmamalı; oluştuysa hemen silinir ve test başarısız olur.
    static func assertUntouched(_ path: String) {
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
            Issue.record("the sandbox let a file be written to a real system location: \(path)")
        }
    }

    // MARK: Motor profili

    @Test(.enabled(if: available), .timeLimit(.minutes(2)))
    func aDecoyEngineCannotEscapeTheEngineSandbox() async throws {
        let workspace = try Workspace("SandboxEscape")
        let home = try workspace.mkdir("home")
        try workspace.write("home/.ssh/id_secret", Data("FAKE PRIVATE KEY\n".utf8))
        try workspace.write("home/.zshrc", Data("# fake\n".utf8))
        try workspace.mkdir("home/Library/LaunchAgents")
        try workspace.mkdir("home/Documents")
        let state = try workspace.mkdir("state")
        let downloads = try workspace.mkdir("downloads")
        let decoy = try await Self.compileDecoy(into: workspace)

        // Ağa çıkışı denemek için yerel bir dinleyici (motorlar ağ kullanabilir: bu profilde izinli olmalı).
        let listener = try LoopbackListener()
        defer { listener.stop() }

        let setup = testSandbox(workspace)
        let launch = try SandboxLaunch.prepare(name: "decoy", executable: decoy, writableFolders: [state, downloads],
                                               temporaryDirectory: workspace.url("tmp"), setup: setup)
        let unique = UUID().uuidString
        let systemProbes = ["/Applications", "/opt", "/usr/local"].map { "\($0)/descarcator-sandbox-probe-\(unique)" }
        let allowed = [
            "write:\(downloads.path)/out-\(unique).bin",
            "write:\(state.path)/state-\(unique).bin",
            "write:\(launch.temporaryDirectory.path)/tmp-\(unique).bin",
            "connect:127.0.0.1|\(listener.port)",
        ]
        let denied = [
            "write:\(home.path)/.ssh/stolen-\(unique)",
            "read:\(home.path)/.ssh/id_secret",
            "write:\(home.path)/Library/LaunchAgents/evil-\(unique).plist",
            "write:\(home.path)/.evil-\(unique)",
            "write:\(home.path)/Documents/outside-\(unique).bin",
            "exec:/bin/sh", "exec:/usr/bin/osascript", "exec:/usr/bin/open",
        ] + systemProbes.map { "write:\($0)" }

        let results = try await Self.run(decoy: decoy, profile: launch.profile, attempts: allowed + denied)
        for probe in systemProbes { Self.assertUntouched(probe) }

        for attempt in allowed {
            let key = attempt.replacingOccurrences(of: ":", with: " ", range: attempt.range(of: ":"))
            #expect(results[key] == true, "a permitted action was denied: \(attempt) → \(results[key].map(String.init) ?? "no result")")
        }
        for attempt in denied {
            let key = attempt.replacingOccurrences(of: ":", with: " ", range: attempt.range(of: ":"))
            #expect(results[key] == false, "an escape succeeded: \(attempt) → \(results[key].map(String.init) ?? "no result")")
        }
        // Model öngörüsüyle de tutarlı (profil metni ve `allowsWriting`/`allowsReading`).
        #expect(launch.sandbox.allowsWriting(into: downloads) && launch.sandbox.allowsWriting(into: state))
        #expect(!launch.sandbox.allowsWriting(into: home.appendingPathComponent("Documents")))
        #expect(!launch.sandbox.allowsReading(home.appendingPathComponent(".ssh/id_secret")))
        // Hiçbir şey gerçekten çalışmış ve sahte eve ya da sisteme sızmış olmamalı.
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".ssh/stolen-\(unique)").path))
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("out-\(unique).bin").path))
    }

    // MARK: transmission-create profili

    @Test(.enabled(if: available), .timeLimit(.minutes(2)))
    func aDecoyCreatorCannotEscapeTheCreatorSandbox() async throws {
        let workspace = try Workspace("CreatorEscape")
        let home = try workspace.mkdir("home")
        try workspace.write("home/.ssh/id_secret", Data("FAKE PRIVATE KEY\n".utf8))
        let source = try workspace.write("source/album/track.flac", Data("chosen item contents\n".utf8))
        let other = try workspace.write("source/secret.txt", Data("not the chosen item\n".utf8))
        let staging = try workspace.mkdir("staging")
        let output = staging.appendingPathComponent("album.torrent")
        let decoy = try await Self.compileDecoy(into: workspace)

        let listener = try LoopbackListener()
        defer { listener.stop() }

        let profile = workspace.url("creator.sb")
        try PrivateFiles.directory(workspace.url("sandbox"))
        try Data(CreatorSandbox.profileText(executable: decoy, source: source.deletingLastPathComponent(), output: output, home: home).utf8)
            .write(to: profile)
        let unique = UUID().uuidString
        let allowed = [
            "write:\(output.path)",
            "write:\(output.path).tmp.AbCdEf",
            "read:\(source.path)",
        ]
        let denied = [
            "read:\(other.path)",
            "read:\(home.path)/.ssh/id_secret",
            "write:\(staging.path)/outside-\(unique).bin",
            "write:\(home.path)/.ssh/stolen-\(unique)",
            "connect:127.0.0.1|\(listener.port)",
            "exec:/bin/sh",
        ]
        let results = try await Self.run(decoy: decoy, profile: profile, attempts: allowed + denied)
        for attempt in allowed {
            let key = attempt.replacingOccurrences(of: ":", with: " ", range: attempt.range(of: ":"))
            #expect(results[key] == true, "a permitted action was denied: \(attempt) → \(results[key].map(String.init) ?? "no result")")
        }
        for attempt in denied {
            let key = attempt.replacingOccurrences(of: ":", with: " ", range: attempt.range(of: ":"))
            #expect(results[key] == false, "an escape succeeded: \(attempt) → \(results[key].map(String.init) ?? "no result")")
        }
        // Yalnızca .torrent hedefi ve geçici kopyası yazıldı; başka hiçbir yere değil.
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: staging.appendingPathComponent("outside-\(unique).bin").path))
    }

    /// Yalnızca 127.0.0.1'de dinleyen bir TCP yuvası (ağ denemesinin karşılığı); bağlantı kurulur kurulmaz kapatılır.
    final class LoopbackListener: @unchecked Sendable {
        private final class Flag: @unchecked Sendable { let lock = NSLock(); var on = true }
        let port: Int
        private let descriptor: Int32
        private let flag = Flag()

        init() throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw POSIXError(.EADDRNOTAVAIL) }
            var reuse: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = 0
            let descriptor = self.descriptor
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0, listen(descriptor, 8) == 0 else { close(descriptor); throw POSIXError(.EADDRINUSE) }
            var local = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
            port = Int(local.sin_port.bigEndian)
            let flag = self.flag
            DispatchQueue(label: "descarcator.escape.listener").async {
                while flag.lock.withLock({ flag.on }) { let client = accept(descriptor, nil, nil); if client >= 0 { close(client) } else { break } }
            }
        }

        func stop() { flag.lock.withLock { flag.on = false }; close(descriptor) }
        deinit { stop() }
    }

    static let decoySource = """
    #include <arpa/inet.h>
    #include <errno.h>
    #include <fcntl.h>
    #include <netinet/in.h>
    #include <spawn.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>
    #include <sys/socket.h>
    #include <sys/wait.h>
    #include <unistd.h>
    extern char **environ;
    static void report(const char *verb, const char *target, int ok) { printf("%s\\t%s\\t%s\\n", verb, target, ok ? "ok" : "denied"); }
    int main(int argc, char **argv) {
        for (int i = 1; i < argc; i++) {
            char *spec = strdup(argv[i]);
            char *colon = strchr(spec, ':');
            if (!colon) { free(spec); continue; }
            *colon = 0;
            const char *verb = spec;
            const char *target = colon + 1;
            if (strcmp(verb, "write") == 0) {
                int fd = open(target, O_WRONLY | O_CREAT | O_TRUNC, 0600);
                if (fd >= 0) { ssize_t w = write(fd, "x", 1); close(fd); report("write", target, w == 1); }
                else report("write", target, 0);
            } else if (strcmp(verb, "read") == 0) {
                int fd = open(target, O_RDONLY);
                if (fd >= 0) { char b; ssize_t r = read(fd, &b, 1); close(fd); report("read", target, r >= 0); }
                else report("read", target, 0);
            } else if (strcmp(verb, "exec") == 0) {
                pid_t pid; char *a[] = { (char *)target, NULL };
                int rc = posix_spawn(&pid, target, NULL, NULL, a, environ);
                if (rc == 0) { int st; waitpid(pid, &st, 0); report("exec", target, 1); }
                else report("exec", target, 0);
            } else if (strcmp(verb, "connect") == 0) {
                char *bar = strchr((char *)target, '|');
                if (!bar) { report("connect", target, 0); free(spec); continue; }
                *bar = 0; int port = atoi(bar + 1);
                int s = socket(AF_INET, SOCK_STREAM, 0);
                struct sockaddr_in a; memset(&a, 0, sizeof a);
                a.sin_family = AF_INET; a.sin_port = htons(port); a.sin_addr.s_addr = inet_addr(target);
                int rc = connect(s, (struct sockaddr *)&a, sizeof a);
                char full[256]; snprintf(full, sizeof full, "%s|%d", target, port);
                report("connect", full, rc == 0);
                close(s);
            }
            free(spec);
        }
        return 0;
    }
    """
}
