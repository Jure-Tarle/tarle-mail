import Foundation
import TMModel

@testable import TMMailContent

func makeEmail(html: String? = nil, text: String? = nil) -> EmailDetail {
    EmailDetail(
        summary: EmailSummary(id: "e1", threadId: "t1", mailboxIds: ["m1"], receivedAt: Date(timeIntervalSince1970: 0)),
        textBody: text, htmlBody: html)
}

/// Content between `<body>` and `</body>` of a rendered document.
func bodyContent(_ rendered: RenderedMail) -> String {
    guard let start = rendered.html.range(of: "<body>"), let end = rendered.html.range(of: "</body>", options: .backwards) else {
        return rendered.html
    }
    return String(rendered.html[start.upperBound..<end.lowerBound])
}

let proxyOrigin = URL(string: "https://mail.example.test")!

func makeProxy() -> RemoteProxy {
    RemoteProxy(origin: proxyOrigin) { url in
        var components = URLComponents(string: "https://mail.example.test/api/v1/remote-images")!
        components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return components.url!
    }!
}
