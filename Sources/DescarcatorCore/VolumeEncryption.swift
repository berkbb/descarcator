// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Bir klasörün diski şifreli mi, çıkarılabilir ya da harici mi (madde 453). İndirme klasörü ya da eşitleme çiftinin yerel
/// klasörü şifrelenmemiş çıkarılabilir bir diskteyse kısa bir not gösterilir; yalnızca bilgi verilir, diske dokunulmaz
/// (yalnızca `URLResourceValues` okunur). Okunamayan değer nil'dir ve not göstermez.
public struct VolumeEncryption: Sendable, Equatable {
    public var isEncrypted: Bool?
    public var isRemovable: Bool?
    public var isInternal: Bool?
    /// Ağ birimleri (SMB, NFS, Descarcator'ın kendi Finder birimleri) yerel değildir: not yalnızca yerel disklerde.
    public var isLocal: Bool?
    /// `volumeTypeName` ("apfs", "hfs", "msdos", "exfat"…), küçük harfle.
    public var typeName: String?

    public init(isEncrypted: Bool?, isRemovable: Bool?, isInternal: Bool?, isLocal: Bool?, typeName: String?) {
        self.isEncrypted = isEncrypted
        self.isRemovable = isRemovable
        self.isInternal = isInternal
        self.isLocal = isLocal
        self.typeName = typeName
    }

    /// Yerel, şifrelenmemiş ve çıkarılabilir ya da harici disk.
    public var needsNote: Bool {
        isLocal == true && isEncrypted == false && (isRemovable == true || isInternal == false)
    }

    /// Finder'ın Şifrele komutu yalnızca APFS ve Mac OS Genişletilmiş disklerde vardır (FAT ve exFAT'te yoktur).
    public var finderCanEncrypt: Bool { typeName == "apfs" || typeName == "hfs" }

    /// Yolun var olan en yakın klasörü (henüz oluşturulmamış indirme klasörü üst klasörünün diskindedir).
    public static func nearestExistingFolder(_ path: String) -> URL {
        var url = URL(fileURLWithPath: path.isEmpty ? "/" : path, isDirectory: true).standardizedFileURL
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
            url = url.deletingLastPathComponent()
        }
        return url
    }

    public static func read(_ url: URL) -> VolumeEncryption? {
        guard let values = try? url.resourceValues(forKeys: [.volumeIsEncryptedKey, .volumeIsRemovableKey, .volumeIsInternalKey,
                                                             .volumeIsLocalKey, .volumeTypeNameKey]) else { return nil }
        return VolumeEncryption(isEncrypted: values.volumeIsEncrypted, isRemovable: values.volumeIsRemovable,
                                isInternal: values.volumeIsInternal, isLocal: values.volumeIsLocal,
                                typeName: values.volumeTypeName?.lowercased())
    }

    /// Klasörün (yoksa var olan en yakın üst klasörün) diskini ana aktörün dışında okur.
    @concurrent
    public static func read(folder path: String) async -> VolumeEncryption? {
        read(nearestExistingFolder(path))
    }
}
