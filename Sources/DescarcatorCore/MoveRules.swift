// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import DescarcatorShared
import Foundation

// MARK: - Yarıda kalan taşımalar (madde 523)

/// Torrent verisini taşımanın kararları (arayüzden ve motordan bağımsız, test edilebilir). Transmission 4.1.4 dosyaları tek
/// tek taşır (`tr_torrent_files::move`); taşıma yarıda kalırsa (yer bitti, çıkış, hata) taşınan dosyalar hedefte, kalanlar
/// eski klasörde durur ve `downloadDir` eski klasörü gösterir. Aynı hedefe yeniden `torrent-set-location` kalanları taşır
/// (eski klasörde bulamadığı dosyayı atlar). Uygulama bu yüzden:
/// - başka bir birime taşımadan önce eski klasörde duran verinin hedefe sığıp sığmadığına bakar (`fits`);
/// - hedefte torrentin kendi taşınmış yarısını başkasının öğesinden ayırır (`survey`): yalnızca uygulamanın o klasöre taşıma
///   başlattığını kaydettiği torrentte, Transmission'ın veri bildirdiği (`bytesCompleted` > 0), eski klasörde artık bulunmayan
///   ve boyu dosyanın boyunu aşmayan sıradan dosya torrentin kendi verisidir. Ad tek başına hiçbir zaman yetmez.
public enum MoveRules {
    /// Bir klasörde torrentin bir dosyasının yerinde duran öğe (dosyanın kendi adıyla ya da ".part" adıyla).
    public enum Item: Equatable, Sendable {
        case none
        /// Sıradan dosya: boyu ve diskte kapladığı bayt (seyrek dosyada daha azdır).
        case file(size: Int64, onDisk: Int64)
        /// Klasör, sembolik bağlantı ya da özel dosya.
        case other
    }

    /// Torrentin bir dosyası ve iki klasördeki durumu.
    public struct File: Equatable, Sendable {
        public var path: String
        public var length: Int64
        /// Transmission'ın bu dosya için bildirdiği bayt (`bytesCompleted`).
        public var completed: Int64
        public var source: Item
        public var target: Item

        public init(path: String, length: Int64, completed: Int64, source: Item, target: Item) {
            self.path = path
            self.length = length
            self.completed = completed
            self.source = source
            self.target = target
        }
    }

    public struct Survey: Equatable, Sendable {
        /// Eski klasörde duran (taşınacak) verinin boyu (seyrek dosyada da bütün boyu).
        public var bytesAtSource: Int64
        /// Hedefte torrentin dosyalarından birinin yerinde bir öğe var.
        public var anyAtTarget: Bool
        /// Hedefte torrentin kendi taşınmış verisi sayılamayan ilk öğenin yolu (yoksa nil).
        public var foreign: String?

        public init(bytesAtSource: Int64, anyAtTarget: Bool, foreign: String?) {
            self.bytesAtSource = bytesAtSource
            self.anyAtTarget = anyAtTarget
            self.foreign = foreign
        }
    }

    /// Hedefteki öğe torrentin kendi taşınmış dosyası mı: Transmission dosyada veri bildiriyor, dosya eski klasörde artık
    /// yok ve hedefteki sıradan dosyanın boyu dosyanın boyunu aşmıyor. Eski klasörde de duran dosya (kopyası yarıda kesilmiş
    /// olabilir) kendi verisi sayılmaz: Transmission yeniden taşırken hedeftekinin üzerine yazardı.
    public static func isOwnMovedFile(_ file: File) -> Bool {
        guard case .file(let size, _) = file.target, file.source == .none else { return false }
        return file.completed > 0 && size <= file.length
    }

    public static func survey(_ files: [File]) -> Survey {
        var result = Survey(bytesAtSource: 0, anyAtTarget: false, foreign: nil)
        for file in files {
            // Hedefin seyrek dosya tutmayan dosya sistemi (exFAT, FAT32) dosyanın bütün boyunu ayırır: yer, diskte kaplanan
            // bayta göre değil boya göre denetlenir.
            if case .file(let size, let onDisk) = file.source { result.bytesAtSource = result.bytesAtSource.saturatingAdding(max(size, onDisk)) }
            guard file.target != .none else { continue }
            result.anyAtTarget = true
            if result.foreign == nil, !isOwnMovedFile(file) { result.foreign = file.path }
        }
        return result
    }

    /// Taşıma başka bir birime mi gidiyor (aynı birimde taşıma yeniden adlandırmadır, yer gerektirmez). Yalnızca metin ve
    /// bağlama tablosu; bağlama tablosu okunamadıysa false.
    public static func crossesVolumes(from source: String, to target: String, mounts: [MountEntry]) -> Bool {
        guard let from = DiskVolumes.mount(containing: source, in: mounts),
              let to = DiskVolumes.mount(containing: target, in: mounts) else { return false }
        return DiskVolumes.kernelPath(from.path) != DiskVolumes.kernelPath(to.path)
    }

    /// `bytes` bayt, madde 67'nin payını bozmadan birime sığar mı; boş alan bilinmiyorsa (ağ birimi) sığar sayılır.
    public static func fits(bytes: Int64, capacity: DiskCapacity?) -> Bool {
        guard let capacity else { return true }
        return DiskSpace.hasRoom(needed: bytes, available: capacity.available,
                                 reserve: DiskSpace.reserve(forVolumeCapacity: capacity.total))
    }

    /// Yarım klasörden hedefe kendiliğinden taşımanın gideceği yer (madde 523): hedef klasörün diski, klasör seçilirken
    /// görülen disk olmalıdır.
    public enum FinalFolder: Equatable, Sendable {
        /// Buraya taşınır (disk başka bir bağlama noktasındaysa oradaki yol).
        case folder(String)
        /// Seçilen disk takılı değil; bağlama noktasında başka bir disk var.
        case otherDisk
        /// Seçilen disk takılı değil.
        case diskMissing
    }

    public static func finalFolder(_ folder: String, on volume: DiskVolume?, mounts: [MountEntry], probe: any DiskProbing) -> FinalFolder {
        switch DiskVolumes.place(of: folder, on: volume, mounts: mounts, probe: probe) {
        case .unchanged: return .folder(folder)
        case .moved(let path): return .folder(path)
        case .diskMissing:
            let point = DiskVolumes.kernelPath(volume?.mountPath ?? "")
            return mounts.contains { DiskVolumes.kernelPath($0.path) == point } ? .otherDisk : .diskMissing
        }
    }

    // MARK: Diske bakan yardımcılar

    /// Klasörde `path` yolundaki öğe (`lstat`; bağlantılar izlenmez), yoksa ".part" adlısı.
    public static func item(_ path: String, in directory: URL) -> Item {
        let base = directory.appendingPathComponent(path).path
        for candidate in [base, base + ".part"] {
            var info = stat()
            guard lstat(candidate, &info) == 0 else { continue }
            guard info.st_mode & S_IFMT == S_IFREG else { return .other }
            let size = Int64(info.st_size)
            return .file(size: size, onDisk: min(size, Int64(info.st_blocks) * 512))
        }
        return .none
    }

    /// Torrentin dosyalarının eski klasördeki ve hedefteki durumu. Diske dokunur: ana aktörün dışında çağrılır.
    public static func probe(_ files: [TransferFile], from source: URL, to target: URL) -> [File] {
        files.map { file in
            File(path: file.path, length: file.length, completed: file.completed,
                 source: item(file.path, in: source), target: item(file.path, in: target))
        }
    }

    /// Torrentin üst öğesi yeniden adlandırıldıysa ("ikisini de tut") dosyaların yeni yolları.
    public static func renamed(_ files: [TransferFile], top old: String, to new: String) -> [TransferFile] {
        guard old != new else { return files }
        return files.map { file in
            var moved = file
            if file.path == old {
                moved.path = new
            } else if file.path.hasPrefix(old + "/") {
                moved.path = new + String(file.path.dropFirst(old.count))
            }
            return moved
        }
    }
}
