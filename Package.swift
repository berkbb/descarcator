// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "Descarcator",
    platforms: [.macOS(.v26)],
    targets: [
        // Motorlar (aria2, transmission-daemon, rclone), yerel RPC istemcileri, aktarım modeli, kayıtlar ve
        // yerelleştirme (arayüzden bağımsız, test edilebilir).
        .target(name: "DescarcatorCore", linkerSettings: [.linkedFramework("IOKit")]),
        // SwiftUI arayüzü.
        .executableTarget(
            name: "Descarcator",
            dependencies: ["DescarcatorCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "DescarcatorCoreTests", dependencies: ["DescarcatorCore"]),
        // Uygulama modeli (AppModel) akışları ve görünümler; gerçek motorlarla çalışır.
        .testTarget(name: "DescarcatorAppTests", dependencies: ["Descarcator", "DescarcatorCore"]),
    ]
)
