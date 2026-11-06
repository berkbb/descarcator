// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 447: "izin verilmedi" hatası macOS'un gizlilik korumasından mı, gerçek bir izin sorunundan mı. Yollar sahte bir ev
/// klasörüdür ya da sınamanın kendi geçici klasörleri; kullanıcının gerçek Masaüstü'ne, Belgeler'ine ve İndirilenler'ine
/// hiç dokunulmaz.
@Suite struct FolderPrivacyTests {
    static let home = "/Users/descarcator-tester"

    @Test func onlyThePermissionErrorPartOfTheEnginesMessageCounts() {
        // aria2 1.37.0: yalnızca son ", cause: " ayracından sonrası; yolda geçen sözcükler sayılmaz.
        #expect(FolderPrivacy.isPermissionError(message: "Failed to open the file \(Self.home)/Desktop/a.bin, cause: Operation not permitted", engine: .aria2))
        #expect(FolderPrivacy.isPermissionError(message: "Failed to make the directory /Volumes/USB/x, cause: Permission denied", engine: .aria2))
        #expect(!FolderPrivacy.isPermissionError(message: "Failed to write into the file /x/Operation not permitted, cause: No space left on device", engine: .aria2))
        #expect(!FolderPrivacy.isPermissionError(message: "Download aborted.", engine: .aria2))
        #expect(!FolderPrivacy.isPermissionError(message: "Permission denied", engine: .aria2), "ayraçsız aria2 iletisi okunmaz")
        // Transmission 4.1.4: son "': " ayracından sonrası, adı vermeyen iletide tamamı.
        #expect(FolderPrivacy.isPermissionError(message: "Couldn't get 'Film.mkv': Permission denied (13)", engine: .transmission))
        #expect(FolderPrivacy.isPermissionError(message: "Operation not permitted", engine: .transmission))
        #expect(!FolderPrivacy.isPermissionError(message: "Couldn't get 'Permission denied.bin': Input/output error (5)", engine: .transmission))
        // rclone v1.75.2: son ": " ayracından sonrası.
        #expect(FolderPrivacy.isPermissionError(message: "open \(Self.home)/Downloads/f.bin.1a2b3c4d.partial: operation not permitted", engine: .rclone))
        #expect(!FolderPrivacy.isPermissionError(message: "write /Volumes/USB/permission denied/f.partial: no space left on device", engine: .rclone))
        #expect(!FolderPrivacy.isPermissionError(message: "mkdir /Volumes/USB: read-only file system", engine: .rclone))
        #expect(!FolderPrivacy.isPermissionError(message: nil, engine: .rclone))
    }

    @Test func protectedPlacesAreTheUsersFoldersICloudDriveAndOtherVolumes() {
        let startup = MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0)
        let data = MountEntry(path: "/System/Volumes/Data", source: "/dev/disk3s5", type: "apfs", owner: 0)
        let usb = MountEntry(path: "/Volumes/USB", source: "/dev/disk9s1", type: "exfat", owner: getuid())
        let nas = MountEntry(path: "/Volumes/Arhiva", source: "//user@nas.local/Arhiva", type: "smbfs", owner: getuid())
        func place(_ path: String, _ mount: MountEntry? = startup) -> FolderPrivacy.Place? {
            FolderPrivacy.place(of: path, home: Self.home, mount: mount)
        }
        #expect(place(Self.home + "/Desktop") == .desktop)
        #expect(place(Self.home + "/Desktop/Filme/2026") == .desktop)
        #expect(place(Self.home + "/desktop/x") == .desktop, "APFS adları büyük küçük harf ayırmaz")
        #expect(place(Self.home + "/Documents/İndirilenler") == .documents)
        #expect(place(Self.home + "/Downloads") == .downloads)
        #expect(place(Self.home + "/Library/Mobile Documents/com~apple~CloudDocs/Filme") == .iCloudDrive)
        #expect(place(Self.home + "/Desktop/../Movies") == nil)
        #expect(place(Self.home + "/Desktopia") == nil)
        #expect(place(Self.home + "/Movies", data) == nil)
        #expect(place("/Users/Shared/Descarcari") == nil)
        #expect(place("/Volumes/USB/Filme", usb) == .removableVolume)
        #expect(place("/Volumes/Arhiva/Filme", nas) == .networkVolume)
        // Bağlama tablosu okunamadı: yalnızca ev klasöründeki yerler bilinir.
        #expect(place("/Volumes/USB/Filme", nil) == nil)
        #expect(place(Self.home + "/Downloads/x", nil) == .downloads)
    }

    @Test func macOSIsNamedOnlyWhenEverythingElseAllowsWriting() {
        func blocked(_ error: Bool, _ place: FolderPrivacy.Place?, _ posix: Bool?, sandbox: Bool = false) -> Bool {
            FolderPrivacy.isBlockedByMacOS(permissionError: error, place: place, posixAllowsWriting: posix, sandboxDenies: sandbox)
        }
        #expect(blocked(true, .desktop, true))
        #expect(blocked(true, .networkVolume, true))
        // Gerçek izin sorunu (POSIX izinleri, okunamayan izinler), korunmayan yer, başka hata, motorun kum havuzu: eskisi gibi.
        #expect(!blocked(true, .desktop, false))
        #expect(!blocked(true, .desktop, nil))
        #expect(!blocked(true, nil, true))
        #expect(!blocked(false, .downloads, true))
        #expect(!blocked(true, .documents, true, sandbox: true))
    }

    @Test func posixBitsDecideForOwnerGroupAndOthers() {
        let me: uid_t = 501, other: uid_t = 502, staff: gid_t = 20, wheel: gid_t = 0
        #expect(FolderPrivacy.allows(mode: 0o755, owner: me, group: staff, user: me, groups: [staff]))
        #expect(!FolderPrivacy.allows(mode: 0o555, owner: me, group: staff, user: me, groups: [staff]))
        #expect(!FolderPrivacy.allows(mode: 0o677, owner: me, group: staff, user: me, groups: [staff]), "sahibin bitleri geçerlidir")
        #expect(FolderPrivacy.allows(mode: 0o775, owner: other, group: staff, user: me, groups: [staff]))
        #expect(!FolderPrivacy.allows(mode: 0o755, owner: other, group: staff, user: me, groups: [staff]))
        #expect(FolderPrivacy.allows(mode: 0o1777, owner: 0, group: wheel, user: me, groups: [staff]))
        #expect(!FolderPrivacy.allows(mode: 0o755, owner: 0, group: wheel, user: me, groups: [staff]))
        #expect(FolderPrivacy.allows(mode: 0o555, owner: other, group: wheel, user: 0, groups: [wheel]))
    }

    @Test func realFoldersAreCheckedAndProbedWithoutLeavingAnything() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorPrivacy-\(UUID().uuidString)", isDirectory: true)
        let open = root.appendingPathComponent("acik", isDirectory: true)
        let locked = root.appendingPathComponent("kilitli", isDirectory: true)
        let immutable = root.appendingPathComponent("degismez", isDirectory: true)
        for folder in [open, locked, immutable] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = open.appendingPathComponent("dosya.bin")
        try Data("x".utf8).write(to: file)
        #expect(chmod(locked.path, 0o555) == 0)
        #expect(chflags(immutable.path, UInt32(UF_IMMUTABLE)) == 0)
        defer {
            _ = chflags(immutable.path, 0)
            _ = chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(FolderPrivacy.posixAllowsWriting(open.path) == true)
        #expect(FolderPrivacy.posixAllowsWriting(open.appendingPathComponent("yeni/alt").path) == true, "motor eksik klasörü oluşturur")
        #expect(FolderPrivacy.posixAllowsWriting(locked.path) == false)
        #expect(FolderPrivacy.posixAllowsWriting(locked.appendingPathComponent("yeni").path) == false)
        #expect(FolderPrivacy.posixAllowsWriting(immutable.path) == false)
        #expect(FolderPrivacy.posixAllowsWriting(file.path) == false)
        // Uygulamanın yazma denemesi: yazılabilen klasörde iz bırakmaz, kilitli klasörde başarısızdır.
        #expect(FolderPrivacy.canCreateFile(in: open))
        #expect(try FileManager.default.contentsOfDirectory(atPath: open.path) == ["dosya.bin"])
        #expect(!FolderPrivacy.canCreateFile(in: locked))
        #expect(!FolderPrivacy.canCreateFile(in: root.appendingPathComponent("yok", isDirectory: true)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path).isEmpty)
        #expect(FolderPrivacy.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
    }

    /// Madde 129: seçilen klasöre neden yazılamayacağı, yalnızca `stat` ve `statfs` ile (hiçbir şey yazılmaz, içi okunmaz).
    /// Salt okunur birim olarak sistem birimi (`/usr`, imzalı ve salt okunur) kullanılır.
    @Test func aChosenFolderSaysWhyItCannotBeWritten() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorChosen-\(UUID().uuidString)", isDirectory: true)
        let open = root.appendingPathComponent("acik", isDirectory: true)
        let noAccess = root.appendingPathComponent("izinsiz", isDirectory: true)
        let locked = root.appendingPathComponent("kilitli", isDirectory: true)
        for folder in [open, noAccess, locked] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        #expect(chmod(noAccess.path, 0o555) == 0)
        #expect(chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
        defer {
            _ = chflags(locked.path, 0)
            _ = chmod(noAccess.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(FolderPrivacy.writeProblem(open.path) == nil)
        #expect(FolderPrivacy.writeProblem(noAccess.path) == .noPermission)
        #expect(FolderPrivacy.writeProblem(locked.path) == .locked)
        #expect(FolderPrivacy.writeProblem("/usr") == .readOnlyVolume)
        // Okunamayan ya da klasör olmayan yol: karar motorun ilk yazmasına kalır.
        #expect(FolderPrivacy.writeProblem(root.appendingPathComponent("yok").path) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: open.path).isEmpty, "hiçbir şey yazılmaz")
    }
}
