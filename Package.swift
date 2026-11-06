// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
    name: "Descarcator",
    platforms: [.macOS(.v26)],
    targets: [
        // Uygulamanın ve Finder Hızlı Bakış eklentisinin ortak parçaları: .torrent ve Metalink okuyucuları, önizleme modeli,
        // adların güvenli gösterimi ve yerelleştirme tabloları. Süreç başlatmaz, ağa çıkmaz, AppKit kullanmaz.
        .target(name: "DescarcatorShared"),
        // Motorlar (aria2, transmission-daemon, rclone), yerel RPC istemcileri, aktarım modeli ve kayıtlar (arayüzden
        // bağımsız, test edilebilir). DescarcatorShared'ı yeniden dışa aktarır.
        .target(name: "DescarcatorCore", dependencies: ["DescarcatorShared"], linkerSettings: [.linkedFramework("IOKit")]),
        // SwiftUI arayüzü.
        .executableTarget(
            name: "Descarcator",
            dependencies: ["DescarcatorCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // Finder Hızlı Bakış eklentisi (Contents/PlugIns/DescarcatorQuickLook.appex, madde 123): yalnızca DescarcatorShared'a
        // bağlıdır; motor, RPC ve süreç kodu içermez (eklentinin kum havuzu alt süreç başlatmayı yasaklar).
        .executableTarget(
            name: "DescarcatorQuickLook",
            dependencies: ["DescarcatorShared"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // Safari web eklentisi (Contents/PlugIns/DescarcatorSafari.appex, madde 8): web dosyaları Chrome ve Edge
        // eklentisininkilerdir; ikili yalnızca uzantı noktasının ana sınıfını taşır (yerel mesajlaşma yok), hiçbir hedefe
        // bağlı değildir.
        .executableTarget(name: "DescarcatorSafari"),
        .testTarget(name: "DescarcatorCoreTests", dependencies: ["DescarcatorCore", "DescarcatorShared"]),
        // Uygulama modeli (AppModel) akışları ve görünümler; gerçek motorlarla çalışır. Hızlı Bakış görünümünün düzen
        // testleri de buradadır.
        .testTarget(name: "DescarcatorAppTests", dependencies: ["Descarcator", "DescarcatorCore", "DescarcatorQuickLook"]),
    ]
)
