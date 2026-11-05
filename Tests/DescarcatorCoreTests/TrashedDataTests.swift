// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Çöp Sepeti'ne taşınan torrent verisi (madde 448): sahte bir ev klasörü ve sahte bir birim kökü geçici klasörlerde;
/// kullanıcının Çöp Sepeti'ne hiç bakılmaz.
@Suite struct TrashedDataTests {
    @Test func onlyTransmissionsNoDataErrorsCount() {
        #expect(TrashedData.isMissingData(transmissionMessage:
            "No data found! Ensure your drives are connected or use \"Set Location\". To re-download, use \"Verify Local Data\" and start the torrent afterwards."))
        #expect(TrashedData.isMissingData(transmissionMessage:
            "Paused torrent as no data was found! Ensure your drives are connected or use \"Set Location\", then use \"Verify Local Data\" again. To re-download, start the torrent."))
        #expect(!TrashedData.isMissingData(transmissionMessage: nil))
        #expect(!TrashedData.isMissingData(transmissionMessage: "No space left on device"))
        #expect(!TrashedData.isMissingData(transmissionMessage: "Couldn't get 'a': Permission denied (13)"))
        // Dosya adı hatanın parçası değildir (madde 87).
        #expect(!TrashedData.isMissingData(transmissionMessage: "Couldn't get 'No data found!.bin': Input/output error (5)"))
    }

    @Test func trashFoldersAreThisUsersOnly() {
        let uid: uid_t = 501
        #expect(TrashedData.trashFolders(mountPoint: "/", home: "/Users/a", uid: uid) == ["/Users/a/.Trash"])
        #expect(TrashedData.trashFolders(mountPoint: "/System/Volumes/Data", home: "/Users/a", uid: uid) == ["/Users/a/.Trash"])
        #expect(TrashedData.trashFolders(mountPoint: "/Volumes/USB", home: "/Users/a", uid: uid) == ["/Volumes/USB/.Trashes/501"])
        // Ev klasörü o birimdeyse ikisi de.
        #expect(TrashedData.trashFolders(mountPoint: "/Volumes/Home", home: "/Volumes/Home/a", uid: uid)
                == ["/Volumes/Home/a/.Trash", "/Volumes/Home/.Trashes/501"])
    }

    @Test func aTrashedItemIsFoundByNameAndSizes() throws {
        let workspace = try Workspace("TrashedData")
        let home = try workspace.mkdir("home")
        let volume = try workspace.mkdir("USB")
        let uid = getuid()
        let homeTrash = TrashedData.trashFolders(mountPoint: "/", home: home.path, uid: uid)
        let volumeTrash = TrashedData.trashFolders(mountPoint: volume.path, home: home.path, uid: uid)
        #expect(volumeTrash == [volume.path + "/.Trashes/\(uid)"])

        // Tek dosya ev klasörünün Çöp Sepeti'nde.
        let file = try workspace.write("home/.Trash/film.bin", Data(count: 1000))
        let single = [TrashedData.File(path: "film.bin", length: 1000)]
        let whole = TrashedData.Match(path: file.path, isPartial: false)
        #expect(TrashedData.locate(name: "film.bin", files: single, in: homeTrash) == whole)
        #expect(TrashedData.locate(name: "film.bin", files: [.init(path: "film.bin", length: 999)], in: homeTrash) == nil)
        #expect(TrashedData.locate(name: "film.bin", files: single, in: volumeTrash) == nil)
        // Kaydedilmiş inode: başka bir öğe aynı ad ve boyutla eşleşmez.
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        #expect(TrashedData.locate(name: "film.bin", files: single, inode: UInt64(info.st_ino), in: homeTrash) == whole)
        #expect(TrashedData.locate(name: "film.bin", files: single, inode: UInt64(info.st_ino) &+ 1, in: homeTrash) == nil)

        // Klasör birimin Çöp Sepeti'nde: her istenen dosya aynı yolda ve boyutta olmalı; fazladan dosyalar (.DS_Store) zararsız.
        try workspace.write("USB/.Trashes/\(uid)/Album/a.bin", Data(count: 10))
        try workspace.write("USB/.Trashes/\(uid)/Album/sub/b.bin", Data(count: 20))
        try workspace.write("USB/.Trashes/\(uid)/Album/.DS_Store", Data(count: 6))
        let album = [TrashedData.File(path: "Album/a.bin", length: 10), TrashedData.File(path: "Album/sub/b.bin", length: 20)]
        let albumPath = volume.path + "/.Trashes/\(uid)/Album"
        #expect(TrashedData.locate(name: "Album", files: album, in: volumeTrash) == .init(path: albumPath, isPartial: false))
        // Eksik ya da daha küçük dosya: verinin bir kısmı (madde 481); daha büyük dosya başka bir öğedir.
        #expect(TrashedData.locate(name: "Album", files: album + [.init(path: "Album/c.bin", length: 1)], in: volumeTrash)
                == .init(path: albumPath, isPartial: true))
        #expect(TrashedData.locate(name: "Album", files: [.init(path: "Album/a.bin", length: 11)], in: volumeTrash)
                == .init(path: albumPath, isPartial: true))
        #expect(TrashedData.locate(name: "Album", files: [.init(path: "Album/a.bin", length: 9)], in: volumeTrash) == nil)
        // Başka bir öğenin altındaki, ".." taşıyan ya da boş yollar hiç eşleşmez.
        #expect(TrashedData.locate(name: "Album", files: [.init(path: "Other/a.bin", length: 10)], in: volumeTrash) == nil)
        #expect(TrashedData.locate(name: "Album", files: [.init(path: "Album/../Album/a.bin", length: 10)], in: volumeTrash) == nil)
        #expect(TrashedData.locate(name: "Album", files: [], in: volumeTrash) == nil)
        #expect(TrashedData.locate(name: "..", files: [.init(path: "../x", length: 0)], in: volumeTrash) == nil)
        // Tek dosyalık torrentin adında bir klasör ya da klasör torrentinin adında bir dosya eşleşmez.
        #expect(TrashedData.locate(name: "Album", files: [.init(path: "Album", length: 0)], in: volumeTrash) == nil)

        // Başka kullanıcının klasörüne hiç bakılmaz: aynı öğe orada olsa da bulunmaz.
        try workspace.write("USB/.Trashes/\(uid &+ 1)/solo.bin", Data(count: 5))
        #expect(TrashedData.locate(name: "solo.bin", files: [.init(path: "solo.bin", length: 5)], in: volumeTrash) == nil)

        // Çöp Sepeti'nde Göster yalnızca adıyla bakar.
        #expect(TrashedData.item(named: "Album", in: homeTrash + volumeTrash) == volume.path + "/.Trashes/\(uid)/Album")
        #expect(TrashedData.item(named: "missing.bin", in: homeTrash + volumeTrash) == nil)
        #expect(TrashedData.item(named: "../home", in: volumeTrash) == nil)
    }

    /// Finder'ın yeniden adlandırdığı öğe ("ad 2", "film 2.mkv"; madde 481) ve kaydedilmiş inode (madde 480), listelemeden.
    @Test func aRenamedItemIsFoundAndARecordedInodeMustMatch() throws {
        let workspace = try Workspace("TrashedRenamed")
        let home = try workspace.mkdir("home")
        let trash = TrashedData.trashFolders(mountPoint: "/", home: home.path, uid: getuid())
        let inode = { (url: URL) -> UInt64 in
            var info = stat()
            return lstat(url.path, &info) == 0 ? UInt64(info.st_ino) : 0
        }

        // Aynı adlı başka bir öğe Çöp Sepeti'ndeyken taşınan dosya "film 2.mkv" olur.
        let older = try workspace.write("home/.Trash/film.mkv", Data(count: 1000))
        let renamed = try workspace.write("home/.Trash/film 2.mkv", Data(count: 1000))
        let film = [TrashedData.File(path: "film.mkv", length: 1000)]
        #expect(TrashedData.locate(name: "film.mkv", files: film, in: trash) == .init(path: older.path, isPartial: false))
        #expect(TrashedData.locate(name: "film.mkv", files: film, inode: inode(renamed), in: trash)
                == .init(path: renamed.path, isPartial: false))
        // Kaydedilmiş inode hiçbir adla uyuşmuyorsa öğe bulunmaz.
        let outside = try workspace.write("home/film.mkv", Data(count: 1000))
        #expect(TrashedData.locate(name: "film.mkv", files: film, inode: inode(outside), in: trash) == nil)
        #expect(TrashedData.locate(name: "film.mkv", files: film, inode: inode(outside), volumePath: home.path, in: trash) == nil)

        // Numaralı adlar sınırlıdır ("ad 20"ye kadar); klasör adındaki nokta iki biçimle de denenir.
        try workspace.write("home/.Trash/clip 21.bin", Data(count: 5))
        #expect(TrashedData.locate(name: "clip.bin", files: [.init(path: "clip.bin", length: 5)], in: trash) == nil)
        try workspace.write("home/.Trash/clip 20.bin", Data(count: 5))
        #expect(TrashedData.locate(name: "clip.bin", files: [.init(path: "clip.bin", length: 5)], in: trash)?.path
                == trash[0] + "/clip 20.bin")
        try workspace.write("home/.Trash/Show.S01 2/e1.bin", Data(count: 7))
        #expect(TrashedData.locate(name: "Show.S01", files: [.init(path: "Show.S01/e1.bin", length: 7)], in: trash)
                == .init(path: trash[0] + "/Show.S01 2", isPartial: false))
        #expect(TrashedData.renamedNames("Album").count == TrashedData.renamedLimit)
        #expect(TrashedData.renamedNames("film.mkv").contains("film 2.mkv") && TrashedData.renamedNames("film.mkv").contains("film.mkv 2"))
        #expect(!TrashedData.renamedNames(".hidden").contains(" 2.hidden"))

        // Zaman damgalı ad tahmin edilemez: kaydedilmiş inode'la, birimde bulunur (yalnızca bir Çöp Sepeti'nin içindeyse).
        let stamped = try workspace.write("home/.Trash/movie.mkv 12-06-39-346.mkv", Data(count: 300))
        let movie = [TrashedData.File(path: "movie.mkv", length: 300)]
        #expect(TrashedData.locate(name: "movie.mkv", files: movie, inode: inode(stamped), in: trash) == nil)
        #expect(TrashedData.locate(name: "movie.mkv", files: movie, inode: inode(stamped), volumePath: home.path, in: trash)
                == .init(path: trash[0] + "/movie.mkv 12-06-39-346.mkv", isPartial: false))
        let kept = try workspace.write("home/Downloads/movie.mkv", Data(count: 300))
        #expect(TrashedData.locate(name: "movie.mkv", files: movie, inode: inode(kept), volumePath: home.path, in: trash) == nil)
    }

    /// Verinin yalnızca bir kısmı Çöp Sepeti'nde (madde 481): küçük ya da eksik dosyalar, `.part` dosyaları; bütün veri
    /// her zaman önce gelir.
    @Test func partOfTheDataInTheTrashIsReportedAsPartial() throws {
        let workspace = try Workspace("TrashedPartial")
        let home = try workspace.mkdir("home")
        let trash = TrashedData.trashFolders(mountPoint: "/", home: home.path, uid: getuid())
        let song = [TrashedData.File(path: "song.mp3", length: 1000)]

        // Yarım tek dosya: Transmission'ın ".part" dosyası ya da daha küçük dosya; boş dosya kanıt sayılmaz.
        let part = try workspace.write("home/.Trash/song.mp3.part", Data(count: 400))
        #expect(TrashedData.locate(name: "song.mp3", files: song, in: trash) == .init(path: part.path, isPartial: true))
        try workspace.write("home/.Trash/empty.mp3", Data())
        #expect(TrashedData.locate(name: "empty.mp3", files: [.init(path: "empty.mp3", length: 10)], in: trash) == nil)
        // Daha küçük bir "track.bin" varken bütün veri "track 2.bin"dedir: bütün veri kazanır.
        try workspace.write("home/.Trash/track.bin", Data(count: 500))
        let whole = try workspace.write("home/.Trash/track 2.bin", Data(count: 1000))
        #expect(TrashedData.locate(name: "track.bin", files: [.init(path: "track.bin", length: 1000)], in: trash)
                == .init(path: whole.path, isPartial: false))

        // Klasörde ".part" dosyası ya da eksik dosya: bir kısmı; hiçbir dosya yoksa ya da hepsi boşsa bulunmaz.
        try workspace.write("home/.Trash/Box/a.bin.part", Data(count: 5))
        try workspace.write("home/.Trash/Box/b.bin", Data(count: 20))
        let box = [TrashedData.File(path: "Box/a.bin", length: 10), TrashedData.File(path: "Box/b.bin", length: 20)]
        #expect(TrashedData.locate(name: "Box", files: box, in: trash) == .init(path: trash[0] + "/Box", isPartial: true))
        try workspace.mkdir("home/.Trash/Bare")
        #expect(TrashedData.locate(name: "Bare", files: [.init(path: "Bare/a.bin", length: 10)], in: trash) == nil)
        try workspace.write("home/.Trash/Zero/a.bin", Data())
        #expect(TrashedData.locate(name: "Zero", files: [.init(path: "Zero/a.bin", length: 10)], in: trash) == nil)
        // Bütün veri tamken ".part" değil asıl dosya sayılır.
        try workspace.write("home/.Trash/done.bin", Data(count: 8))
        try workspace.write("home/.Trash/done.bin.part", Data(count: 4))
        #expect(TrashedData.locate(name: "done.bin", files: [.init(path: "done.bin", length: 8)], in: trash)
                == .init(path: trash[0] + "/done.bin", isPartial: false))
    }
}
