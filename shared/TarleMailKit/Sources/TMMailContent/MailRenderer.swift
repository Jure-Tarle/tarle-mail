import Foundation
import SwiftSoup
import TMModel

public struct RenderOptions: Sendable {
    /// The user's approval to load remote images. Takes effect only together with a ``RemoteProxy``.
    public var allowRemote: Bool
    public var proxy: RemoteProxy?
    /// Local URLs of inline parts by Content-ID (`cid:` references).
    public var inlineImages: [String: URL]
    /// Text of the control that expands a collapsed quote.
    public var quoteToggleLabel: String

    public init(
        allowRemote: Bool = false, proxy: RemoteProxy? = nil, inlineImages: [String: URL] = [:],
        quoteToggleLabel: String = "Show quoted text"
    ) {
        self.allowRemote = allowRemote
        self.proxy = proxy
        self.inlineImages = inlineImages
        self.quoteToggleLabel = quoteToggleLabel
    }
}

public struct RenderedMail: Equatable, Sendable {
    /// A complete HTML document with the CSP meta tag first in `<head>`.
    public var html: String
    /// Every remote URL the mail references, in document order.
    public var remoteResources: [RemoteResource]
    public var trackingPixelCount: Int
    /// Active content, an unsafe URL or an unsafe style declaration was removed.
    public var hasBlockedContent: Bool
    /// Remote images are loaded, through the proxy. False means they are replaced by placeholders.
    public var remoteContentLoaded: Bool
    public var quoteBlockCount: Int
    /// The policy that is also embedded in ``html``; the web view can pair it with a content rule list.
    public var contentSecurityPolicy: String

    public var hasRemoteContent: Bool { !remoteResources.isEmpty }
}

/// Sanitizing and parsing take time proportional to the mail size (bounded by the sanitizer's input limits, which
/// fall back to escaped text), so call `render` off the main actor.
public enum MailRenderer {
    public static func render(_ email: EmailDetail, options: RenderOptions = RenderOptions()) -> RenderedMail {
        render(BodySelector.select(from: email), options: options)
    }

    public static func render(_ body: MailBody, options: RenderOptions = RenderOptions()) -> RenderedMail {
        let source: String
        switch body {
        case .html(let html): source = html
        case .plainText(let text): source = PlainTextConverter.html(from: text)
        case .empty: source = ""
        }

        let sanitized = HTMLSanitizer.sanitize(source)
        let processor = RemoteContentProcessor(proxy: options.proxy, allowRemote: options.allowRemote, inlineImages: options.inlineImages)
        var bodyHTML = ""
        var outcome = RemoteContentOutcome()
        var quoteCount = 0
        var failed = false
        do {
            let document = try SwiftSoup.parse(sanitized.html)
            _ = document.outputSettings().prettyPrint(pretty: false)
            if let body = document.body() {
                outcome = try processor.process(body: body)
                quoteCount = try QuoteDetector.wrapQuotes(in: body, toggleLabel: options.quoteToggleLabel)
                bodyHTML = try body.html()
            }
        } catch {
            failed = true
            outcome = RemoteContentOutcome()
            quoteCount = 0
            bodyHTML = ""
        }

        let loaded = processor.loadsRemote && !outcome.rejectedProxyURL
        let policy = contentSecurityPolicy(
            imageOrigins: (loaded ? [options.proxy?.origin].compactMap { $0 } : []) + outcome.inlineSchemes.sorted().map { $0 + ":" })
        return RenderedMail(
            html: document(body: bodyHTML, policy: policy),
            remoteResources: outcome.resources,
            trackingPixelCount: outcome.trackingPixelCount,
            hasBlockedContent: sanitized.hasBlockedContent || failed || outcome.rejectedProxyURL || outcome.droppedResources,
            remoteContentLoaded: loaded && !outcome.resources.isEmpty,
            quoteBlockCount: quoteCount,
            contentSecurityPolicy: policy)
    }

    /// `default-src 'none'` plus images from `data:`, `cid:` and the given origins. The extra directives close
    /// what `default-src` does not cover.
    static func contentSecurityPolicy(imageOrigins: [String]) -> String {
        var seen = Set<String>()
        let images = (["data:", "cid:"] + imageOrigins).filter { seen.insert($0).inserted }.joined(separator: " ")
        return "default-src 'none'; img-src \(images); style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"
    }

    private static func document(body: String, policy: String) -> String {
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"\(HTMLEscaping.escapeAttribute(policy))\">"
            + "<meta name=\"referrer\" content=\"no-referrer\">"
            + "<meta http-equiv=\"x-dns-prefetch-control\" content=\"off\">"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            + "</head><body>\(body)</body></html>"
    }
}
