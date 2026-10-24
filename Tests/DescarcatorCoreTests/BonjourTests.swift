// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Yerel ağdaki sunucular (Bonjour): hizmet türlerinin profilleri, çözülen adresle doldurulan taslak, bağlantı adı ve
/// Info.plist'teki izin anahtarları. Testler yerel ağı taramaz (macOS yerel ağ izni ve çok noktaya yayın gerekirdi).
@Suite struct BonjourTests {
    @Test func serviceTypesOpenTheirProfileWithServerAndPort() {
        let resolved = ResolvedServer(host: "nas.local", port: 2222)
        let sftp = NearbyServer(name: "Ev NAS", type: .sftp).draft(resolved: resolved, existingNames: [])
        #expect(sftp.profile == .sftp && sftp.name == "Ev NAS" && sftp.values == [.host: "nas.local", .port: "2222"])
        #expect(sftp.problems(existingNames: []).isEmpty)
        let smb = NearbyServer(name: "Ofis", type: .smb).draft(resolved: ResolvedServer(host: "ofis.local", port: 445), existingNames: [])
        #expect(smb.profile == .smb && smb.parameters == ["host": "ofis.local", "port": "445"])
        let ftp = NearbyServer(name: "Yazıcı", type: .ftp).draft(resolved: ResolvedServer(host: "yazici.local", port: 21), existingNames: [])
        #expect(ftp.profile == .ftp && ftp.values[.port] == "21")
        #expect(ConnectionProfile.smb.fields.contains(.port) && ConnectionProfile.smb.defaults[.port] == "445")
    }

    @Test func webdavAddressesUseTheTXTPath() {
        let dav = NearbyServer(name: "Disk", type: .webdav, txt: ["path": "/dav/files"])
        #expect(dav.draft(resolved: ResolvedServer(host: "disk.local", port: 80), existingNames: []).values[.url] == "http://disk.local/dav/files")
        #expect(dav.draft(resolved: ResolvedServer(host: "disk.local", port: 8080), existingNames: []).values[.url] == "http://disk.local:8080/dav/files")
        let secure = NearbyServer(name: "Disk", type: .webdavs, txt: ["path": "webdav"])
        let draft = secure.draft(resolved: ResolvedServer(host: "disk.local", port: 443), existingNames: [])
        #expect(draft.profile == .webdav && draft.values[.url] == "https://disk.local/webdav")
        #expect(draft.problems(existingNames: []).isEmpty)
        #expect(NearbyServer(name: "D", type: .webdav).draft(resolved: ResolvedServer(host: "d.local", port: 80), existingNames: []).values[.url]
            == "http://d.local/")
    }

    @Test func instanceNamesBecomeFreeRcloneNames() {
        #expect(NearbyServer.connectionName(from: "Berk'in NAS'ı (2)", existing: []) == "Berkin NASı 2")
        #expect(NearbyServer.connectionName(from: "- yalnızca: ?", existing: []) == "yalnızca")
        #expect(NearbyServer.connectionName(from: "///", existing: []) == "server")
        #expect(NearbyServer.connectionName(from: "Ev NAS", existing: ["Ev NAS"]) == "Ev NAS 2")
        let long = NearbyServer.connectionName(from: String(repeating: "a", count: 90), existing: [])
        #expect(long.count == 64 && ConnectionDraft.isValidName(long))
    }

    @Test func resolvedHostsDropTheTrailingDotAndPortsAreHostOrder() {
        let resolved = ResolvedServer(hostTarget: "nas.local.", networkPort: UInt16(8022).bigEndian)
        #expect(resolved == ResolvedServer(host: "nas.local", port: 8022))
    }

    /// macOS yalnızca Info.plist'te adı geçen hizmet türlerinin taranmasına izin verir; açıklama her dilde çevrilir.
    @Test func infoPlistDeclaresTheBrowsedServicesAndLocalNetworkUse() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["NSBonjourServices"] as? [String] == BonjourServiceType.allCases.map(\.rawValue))
        #expect((plist["NSLocalNetworkUsageDescription"] as? String)?.isEmpty == false)
        for code in AppLanguage.supportedCodes {
            let url = packageRoot.appendingPathComponent("Resources/\(code).lproj/InfoPlist.strings")
            let table = try #require(StringTable.load(contentsOf: url))
            #expect(table["NSLocalNetworkUsageDescription"]?.contains("SFTP") == true, "\(code)")
        }
    }
}
