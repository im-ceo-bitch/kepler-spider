import XCTest
import UIKit
import Vision
import PDFKit
import AVFoundation
@testable import Console

final class SpyderCardsBlock05Tests: XCTestCase {
    typealias C = SpyderCardPolicy
    typealias S = SpyderSpacePolicy
    func testLocalProjectionAndPhysicalLink() throws {
        var source=S.Content(title:"Demo",template:.pure)
        source.phone="+998901234567"
        source.studio = .init()
        source.studio?.showContacts=false
        let invalid=C.Publication(handle:"aziz",space:"personal",content:source)
        XCTAssertNil(C.Target.profile(invalid))
        let published=C.Publication(handle:"aziz",space:"personal",content:source.publicProjection)
        let profile=try XCTUnwrap(C.Target.profile(published))
        XCTAssertEqual(profile.url.absoluteString,"https://id.spyder.ac/@aziz/personal")
        let person=try C.person(source,options:.init())
        XCTAssertNil(person.phone)
        XCTAssertFalse(String(decoding:try C.vcard(person,target:nil),as:UTF8.self).contains("URL:"))
        let link=C.Link(id:String(repeating:"a",count:32),label:"Office",createdAt:1,revoked:false)
        let physical=try XCTUnwrap(C.Target.card(published,link:link))
        XCTAssertEqual(Array(try C.ndef(physical).prefix(2)),[0xd1,0x01])
        XCTAssertThrowsError(try C.ndef(profile))
    }

    #if SPYDER_MESSENGER_V2
    private func art(paper:C.Paper = .nfc,social:C.Social = .story,local:Bool=false) throws -> SpyderCardArtwork {
        let content=S.Content(title:"Aziz Demo",template:.corporate,kind:.business,role:"Director",phone:"+998901234567",email:"demo@example.com")
        let snapshot=C.Publication(handle:"aziz",space:"auto",content:content)
        var options=C.Options();options.paper=paper;options.social=social
        let target:C.Target? = local ? nil : try XCTUnwrap(C.Target.profile(snapshot))
        return SpyderCardArtwork(content:content,person:try C.person(content,options:options),target:target,options:options,photo:nil,labels:.init(local:"Local",contact:"Contact",scan:"Open site",nfc:"Physical",site:"Spyder ID"))
    }
    private func decodeQR(_ image:UIImage)throws->[String]{
        let request=VNDetectBarcodesRequest()
        request.symbologies=[.qr]
        try VNImageRequestHandler(cgImage:XCTUnwrap(image.cgImage)).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
    func testRealQRCodeAndPrintBoxes() throws {
        for paper in C.Paper.allCases{
            let artwork=try art(paper:paper)
            let expected=try XCTUnwrap(artwork.target).url.absoluteString
            let image=try SpyderCardRenderer.card(artwork,side:.back,printMode:true)
            XCTAssertEqual(image.cgImage?.width,paper.pixelWidth)
            XCTAssertEqual(image.cgImage?.height,paper.pixelHeight)
            XCTAssertTrue(try decodeQR(image).contains(expected))
            let document=try XCTUnwrap(PDFDocument(data:SpyderCardRenderer.pdf(artwork)))
            XCTAssertEqual(document.pageCount,2)
            let page=try XCTUnwrap(document.page(at:0))
            XCTAssertEqual(page.bounds(for:.trimBox).width,CGFloat(paper.widthMM*72/25.4),accuracy:0.02)
            XCTAssertEqual(page.bounds(for:.trimBox).height,CGFloat(paper.heightMM*72/25.4),accuracy:0.02)
            XCTAssertEqual(page.bounds(for:.bleedBox).width,CGFloat((paper.widthMM+6)*72/25.4),accuracy:0.02)
        }
        let local=try art(local:true)
        XCTAssertTrue(try decodeQR(SpyderCardRenderer.card(local,side:.back)).isEmpty)
    }
    func testSocialSizesAndSilentVideo() async throws {
        for social in C.Social.allCases{
            let artwork=try art(social:social)
            let poster=try SpyderCardRenderer.poster(artwork)
            XCTAssertEqual(poster.cgImage?.width,social.width)
            XCTAssertEqual(poster.cgImage?.height,social.height)
            XCTAssertTrue(try decodeQR(poster).contains(try XCTUnwrap(artwork.target).url.absoluteString))
        }
        let dir=try SpyderCardExport.directory()
        defer{try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("test.mp4")
        try await SpyderCardMovie.write(poster:SpyderCardRenderer.poster(art(social:.wide)),to:url)
        let asset=AVURLAsset(url:url)
        let duration=try await asset.load(.duration)
        let audio=try await asset.loadTracks(withMediaType:.audio)
        let video=try await asset.loadTracks(withMediaType:.video)
        XCTAssertEqual(duration.seconds,4,accuracy:0.1)
        XCTAssertTrue(audio.isEmpty)
        XCTAssertEqual(video.count,1)
    }
    #endif
}
