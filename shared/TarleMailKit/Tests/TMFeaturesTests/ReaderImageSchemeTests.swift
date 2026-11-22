import Foundation
import Testing
import TMModel
import TMNetworking
@testable import TMFeatures

@MainActor
struct ReaderImageSchemeTests {
    private let logo = BlobRef(kind: .attachment, id: "a1")
    private let remoteHTML = #"<p>Hi</p><img src="https://cdn.example/logo.png?a=1&b=2">"#

    private func logoPart(type: String = "image/png", size: Int = 3, cid: String? = "logo@example") -> TMModel.Attachment {
        TMModel.Attachment(blobId: logo, name: "logo.png", type: type, size: size, cid: cid, isInline: true)
    }

    private func cache() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "tm-inline-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func open(
        _ f: Fixture, html: String, attachments: [TMModel.Attachment] = [], scheme: String? = "tmimg", cache: URL
    ) async throws -> ReaderModel {
        try await f.store.upsertEmails([email("e1", at: 100, keywords: [.seen])])
        f.backend.setDetail(detail(email("e1", at: 100, keywords: [.seen]), html: html, attachments: attachments))
        let model = ReaderModel(
            session: f.session, markReadPolicy: .never, imageScheme: scheme, inlineCacheRoot: cache, sleep: instantSleep)
        await model.open(emailId: "e1")
        return model
    }

    // MARK: Remote images

    @Test func sharedSchemeNameIsTmimg() {
        #expect(ReaderModel.imageScheme == "tmimg")
    }

    @Test func approvedRemoteImagesAreRenderedForTheAppScheme() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = try await open(f, html: remoteHTML, cache: cache())
        #expect(model.remoteDecision == .blocked)
        #expect(model.rendered?.html.contains("tmimg://") == false)

        await model.allowRemoteContentOnce()
        let rendered = try #require(model.rendered)
        #expect(rendered.html.contains(#"src="tmimg://i/?url=https%3A%2F%2Fcdn.example%2Flogo.png%3Fa%3D1%26b%3D2""#))
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: tmimg:;"))
        #expect(!rendered.html.contains("mail.example.test"))
    }

    @Test func withoutASchemeTheServerProxyIsUsed() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = try await open(f, html: remoteHTML, scheme: nil, cache: cache())
        await model.allowRemoteContentOnce()
        #expect(model.rendered?.html.contains("https://mail.example.test/api/v1/remote-images?url=") == true)
    }

    @Test func schemeRequestsGoThroughTheProxyWithTheKeyAndNothingElseDoes() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.on("GET", "/api/v1/remote-images") { _ in
            HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: Data([1, 2, 3]))
        }
        let model = try await open(f, html: remoteHTML, cache: cache())

        let (data, mime) = try await model.loadProxiedImage(
            url: URL(string: "tmimg://i/?url=https%3A%2F%2Fcdn.example%2Flogo.png%3Fa%3D1%26b%3D2")!)
        #expect(data == Data([1, 2, 3]) && mime == "image/png")
        let request = try #require(f.http.requests("GET", "/api/v1/remote-images").first)
        #expect(request.url.host() == "mail.example.test")
        #expect(request.credential == Credential(bearerKey: "ep_test_key"))
        #expect(request.url.absoluteString.contains("url=https%3A%2F%2Fcdn.example%2Flogo.png%3Fa%3D1%26b%3D2"))

        for refused in ["tmimg://other/?url=https%3A%2F%2Fcdn.example%2Fa.png", "tmimg://i/", "tmimg://i/?url=file%3A%2F%2F%2Fetc%2Fpasswd", "tmimg://c/7"] {
            await #expect(throws: ReaderError.unsupportedImageURL, "\(refused)") {
                try await model.loadProxiedImage(url: URL(string: refused)!)
            }
        }
        #expect(f.http.requests("GET", "/api/v1/remote-images").count == 1)
    }

    // MARK: Inline images

    @Test func inlineImagesAreDownloadedAndServedThroughTheScheme() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.backend.setDownload(logo, data: Data([9, 9, 9]))
        let root = cache()
        let model = try await open(
            f, html: #"<p>Hi</p><img src="cid:logo@example">"#, attachments: [logoPart()], cache: root)

        #expect(f.backend.downloads == ["att~a1"])
        let rendered = try #require(model.rendered)
        #expect(rendered.html.contains(#"src="tmimg://c/0""#))
        #expect(rendered.contentSecurityPolicy.contains("img-src data: cid: tmimg:;"))
        let (data, mime) = try await model.loadProxiedImage(url: URL(string: "tmimg://c/0")!)
        #expect(data == Data([9, 9, 9]) && mime == "image/png")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)

        model.close()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        await #expect(throws: ReaderError.unsupportedImageURL) {
            try await model.loadProxiedImage(url: URL(string: "tmimg://c/0")!)
        }
    }

    @Test func withoutASchemeInlineImagesPointAtTheDownloadedFile() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.backend.setDownload(logo, data: Data([9, 9, 9]))
        let root = cache()
        let model = try await open(
            f, html: #"<img src="cid:logo@example">"#, attachments: [logoPart()], scheme: nil, cache: root)
        let html = try #require(model.rendered?.html)
        let match = try #require(html.firstMatch(of: /src="(file:[^"]+)"/))
        let file = try #require(URL(string: String(match.1)))
        #expect(try Data(contentsOf: file) == Data([9, 9, 9]))
        #expect(file.path.hasPrefix(root.resolvingSymlinksInPath().path) || file.path.hasPrefix(root.path))
        model.close()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aFailedInlineDownloadLeavesABlankImageAndTheMessageOpens() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.backend.setDownloadError(LoadFailure.offline)
        let model = try await open(f, html: #"<p>Text</p><img src="cid:logo@example">"#, attachments: [logoPart()], cache: cache())
        #expect(model.state == .loaded)
        #expect(model.rendered?.html.contains("Text") == true)
        #expect(model.rendered?.html.contains("cid:logo") == false)
        #expect(model.rendered?.html.contains("tmimg://c") == false)
    }

    @Test func onlySmallImagePartsWithAContentIdAreDownloaded() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let parts = [
            logoPart(type: "application/pdf"), logoPart(cid: nil), logoPart(size: ReaderModel.maxImageBytes + 1),
        ]
        _ = try await open(f, html: #"<img src="cid:logo@example">"#, attachments: parts, cache: cache())
        #expect(f.backend.downloads.isEmpty)
    }
}
