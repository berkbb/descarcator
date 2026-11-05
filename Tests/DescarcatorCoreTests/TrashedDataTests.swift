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
        #expect(TrashedData.locate(name: "film.bin", files: single, in: homeTrash) == file.path)
        #expect(TrashedData.locate(name: "film.bin", files: [.init(path: "film.bin", length: 999)], in: homeTrash) == nil)
        #expect(TrashedData.locate(name: "film.bin", files: single, in: volumeTrash) == nil)
        // Kaydedilmiş inode: başka bir öğe aynı ad ve boyutla eşleşmez.
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        #expect(TrashedData.locate(name: "film.bin", files: single, inode: UInt64(info.st_ino), in: homeTrash) == file.path)
        #expect(TrashedData.locate(name: "film.bin", files: single, inode: UInt64(info.st_ino) &+ 1, in: homeTrash) == nil)

        // Klasör birimin Çöp Sepeti'nde: her istenen dosya aynı yolda ve boyutta olmalı; fazladan dosyalar (.DS_Store) zararsız.
        try workspace.write("USB/.Trashes/\(uid)/Album/a.bin", Data(count: 10))
        try workspace.write("USB/.Trashes/\(uid)/Album/sub/b.bin", Data(count: 20))
        try workspace.write("USB/.Trashes/\(uid)/Album/.DS_Store", Data(count: 6))
        let album = [TrashedData.File(path: "Album/a.bin", length: 10), TrashedData.File(path: "Album/sub/b.bin", length: 20)]
        #expect(TrashedData.locate(name: "Album", files: album, in: volumeTrash) == volume.path + "/.Trashes/\(uid)/Album")
        #expect(TrashedData.locate(name: "Album", files: album + [.init(path: "Album/c.bin", length: 1)], in: volumeTrash) == nil)
        #expect(TrashedData.locate(name: "Album", files: [.init(path: "Album/a.bin", length: 11)], in: volumeTrash) == nil)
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
}
