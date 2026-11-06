// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 76: Arhivar'a giden olayın biçimi ve desteğin Info.plist'ten okunması. Olay yalnızca kurulur, gönderilmez.
@Suite struct ArhivarExtractHandoffTests {
    @Test func theOpenEventCarriesTheFilesInOrderAndTheRequestID() throws {
        let urls = [URL(fileURLWithPath: "/tmp/İndirmeler/paket.zip"), URL(fileURLWithPath: "/tmp/İndirmeler/film.part1.rar")]
        let event = ArhivarExtractHandoff.openEvent(for: urls, requestID: "0A1B2C3D-0000-4000-8000-000000000076")
        #expect(event.eventClass == ArhivarExtractHandoff.fourCharCode("aevt"))
        #expect(event.eventID == ArhivarExtractHandoff.fourCharCode("odoc"))
        let list = try #require(event.paramDescriptor(forKeyword: ArhivarExtractHandoff.fourCharCode("----")))
        #expect(list.numberOfItems == 2)
        #expect((1...list.numberOfItems).map { list.atIndex($0)?.fileURLValue } == urls)
        #expect(event.paramDescriptor(forKeyword: ArhivarExtractHandoff.requestKeyword)?.stringValue == "0A1B2C3D-0000-4000-8000-000000000076")
        // Arhivar'ın sözleşmesiyle aynı değerler (Arhivar `ExtractHandoff`).
        #expect(ArhivarExtractHandoff.requestKeyword == 0x4172_5868) // 'ArXh'
        #expect(ArhivarExtractHandoff.finishedNotification.rawValue == "com.babadogantech.arhivar.extractHandoffFinished")
        #expect(ArhivarExtractHandoff.infoKey == "ArhivarExtractHandoff")
    }

    @Test func supportIsReadFromTheInfoDictionary() {
        #expect(ArhivarExtractHandoff.supports(infoDictionary: ["ArhivarExtractHandoff": 1]))
        #expect(ArhivarExtractHandoff.supports(infoDictionary: ["ArhivarExtractHandoff": NSNumber(value: 2)]))
        // Eski Arhivar (anahtar yok), yanlış tür ya da okunamayan Info.plist: Finder hizmeti.
        #expect(!ArhivarExtractHandoff.supports(infoDictionary: ["CFBundleShortVersionString": "1.5.4"]))
        #expect(!ArhivarExtractHandoff.supports(infoDictionary: ["ArhivarExtractHandoff": "1"]))
        #expect(!ArhivarExtractHandoff.supports(infoDictionary: ["ArhivarExtractHandoff": 0]))
        #expect(!ArhivarExtractHandoff.supports(infoDictionary: nil))
    }

    @Test func resultCodesMapInRequestOrder() {
        let codes = ["extracted", "warnings", "failed", "cancelled", "skipped"]
        #expect(ArhivarExtractHandoff.codes(in: ["version": 1, "results": codes]) == codes)
        #expect(ArhivarExtractHandoff.statuses(codes: codes, count: 5) == [.extracted, .warnings, .failed, .cancelled, .skipped])
        #expect(ArhivarExtractHandoff.statuses(codes: codes, count: 4) == nil)
        #expect(ArhivarExtractHandoff.Status.allCases.filter(\.isFailure) == [.failed, .skipped])
        #expect(ArhivarExtractHandoff.codes(in: ["results": "extracted"]) == nil)
    }
}
