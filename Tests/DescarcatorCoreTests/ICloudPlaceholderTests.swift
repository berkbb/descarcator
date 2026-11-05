// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Yalnızca iCloud'da duran (dataless) dosyalar (madde 449). Gerçek bir dataless dosya iCloud olmadan oluşturulamaz:
/// bayrak `SourceCheck.injectedDataless` kapısıyla verilir; gerçek iCloud davranışı elle denenir.
struct ICloudPlaceholderTests {
    /// Tarama dataless dosyaları ve klasörleri açmadan bulur, klasörlerin içine inmez, mantıksal boyutlarını toplar ve köke
    /// bağlı, glob karakterleri kaçışlı dışlama kuralları kurar; bayraksız dosyalar dokunulmadan kalır.
    @Test func scanReportsDatalessItemsAndBuildsAnchoredExcludes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DescICloud-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("alt/Bulut"), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: root.appendingPathComponent("rapor[1].pdf"))
        try Data(count: 24).write(to: root.appendingPathComponent("alt/not.txt"))
        try Data("iç".utf8).write(to: root.appendingPathComponent("alt/Bulut/iç.txt"))
        try Data("yerel".utf8).write(to: root.appendingPathComponent("yerel.txt"))
        let real = EngineSandbox.resolved(root).path
        let injected: Set = [real + "/rapor[1].pdf", real + "/alt/not.txt", real + "/alt/Bulut"]
        SourceCheck.injectedDataless.withLock { $0.formUnion(injected) }
        defer { SourceCheck.injectedDataless.withLock { $0.subtract(injected) } }

        let check = SourceCheck.scan(root, links: PersonalDataLinks(rules: []))
        #expect(check.datalessFiles == ["alt/not.txt", "rapor[1].pdf"])
        #expect(check.datalessFolders == ["alt/Bulut"], "dataless klasörün içine inilmez")
        #expect(check.datalessItems == ["alt/Bulut", "alt/not.txt", "rapor[1].pdf"])
        #expect(check.datalessBytes == 1024)
        #expect(check.leftOut.isEmpty && check.specialFiles.isEmpty)
        #expect(check.excludeRules == ["/alt/Bulut", "/alt/Bulut/**", "/alt/not.txt", "/rapor\\[1\\].pdf"])

        #expect(SourceCheck.datalessSize(root.appendingPathComponent("rapor[1].pdf")) == 1000)
        #expect(SourceCheck.datalessSize(root.appendingPathComponent("yerel.txt")) == nil)
        #expect(SourceCheck.datalessSize(root.appendingPathComponent("alt/Bulut")) == nil, "klasör tek dosya değildir")
        // Bekleme sınırlıdır ve yalnızca hâlâ dataless olanları döndürür.
        let pending = await ICloudPlaceholders.waitUntilLocal([real + "/yerel.txt", real + "/alt/not.txt"], limit: .milliseconds(50))
        #expect(pending == [real + "/alt/not.txt"])
    }
}
