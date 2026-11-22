import Foundation
import SwiftSoup

/// The server proxy (B4 `GET /api/v1/remote-images`) that remote images are loaded through once the user allows
/// them. Remote content is never loaded directly: without a proxy it stays blocked.
public struct RemoteProxy: Sendable {
    /// `scheme://host[:port]` (or `scheme:` for an app scheme), used for the CSP `img-src`.
    public let origin: String
    let rewrite: @Sendable (URL) -> URL
    /// Set for an app scheme proxy: the rewritten URLs must carry it.
    private let appScheme: String?

    /// Host of the URLs an app scheme proxy produces: `<scheme>://i/?url=<percent-encoded remote URL>`.
    public static let appSchemeHost = "i"

    /// Fails unless `origin` is an http(s) URL with a plain host.
    public init?(origin: URL, rewrite: @escaping @Sendable (URL) -> URL) {
        guard let origin = Self.originString(of: origin) else { return nil }
        self.origin = origin
        self.rewrite = rewrite
        appScheme = nil
    }

    /// A proxy behind an app-defined URL scheme, for web views that cannot send the account's key themselves: the
    /// renderer writes `<scheme>://i/?url=<remote URL>` and the CSP allows `img-src <scheme>:`; the app answers those
    /// requests (see ``remoteURL(inRequest:scheme:)``). Fails for a scheme that is malformed or one the web owns.
    public init?(scheme: String) {
        let scheme = scheme.lowercased()
        guard let first = scheme.unicodeScalars.first, ("a"..."z").contains(first),
            scheme.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0) }),
            !Self.reservedSchemes.contains(scheme)
        else { return nil }
        origin = scheme + ":"
        appScheme = scheme
        rewrite = { remote in
            var components = URLComponents()
            components.scheme = scheme
            components.host = Self.appSchemeHost
            components.path = "/"
            components.percentEncodedQuery = "url=" + Self.encode(remote.absoluteString)
            return components.url ?? remote
        }
    }

    /// The remote http(s) URL behind a `<scheme>://i/?url=…` request, or nil for anything else.
    public static func remoteURL(inRequest request: URL, scheme: String) -> URL? {
        guard request.scheme?.lowercased() == scheme.lowercased(), request.host()?.lowercased() == appSchemeHost,
            let components = URLComponents(url: request, resolvingAgainstBaseURL: false),
            let value = components.queryItems?.first(where: { $0.name == "url" })?.value
        else { return nil }
        return URLSafety.webURL(URLSafety.cleaned(value))
    }

    private static let reservedSchemes: Set<String> = [
        "http", "https", "javascript", "vbscript", "data", "file", "blob", "about", "cid", "mailto", "tel", "ftp",
    ]

    /// Whether the URL the rewrite closure produced points back to this proxy.
    func accepts(_ url: URL) -> Bool {
        if let appScheme { return url.scheme?.lowercased() == appScheme && url.host()?.lowercased() == Self.appSchemeHost }
        return Self.originString(of: url) == origin
    }

    /// Everything but unreserved characters, so `&`, `=`, `+` and `?` of the remote URL stay inside the value.
    private static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func originString(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host?.lowercased(), !host.isEmpty,
            host.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || "-.".unicodeScalars.contains($0) })
        else { return nil }
        return scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
    }
}

/// A remote URL referenced by the mail.
public struct RemoteResource: Hashable, Sendable {
    public enum Kind: Sendable {
        case image
        case srcset
        case background
    }

    public var url: URL
    public var kind: Kind
    public var isTrackingPixel: Bool
}

struct RemoteContentOutcome {
    var resources: [RemoteResource] = []
    /// Resources beyond ``maxRecordedResources`` are still neutralized, but not listed.
    var droppedResources = false
    var trackingPixelCount = 0
    /// A resource stayed blocked although loading was allowed (the proxy returned an unusable URL).
    var rejectedProxyURL = false
    /// URL schemes of resolved `cid:` images, needed for the CSP.
    var inlineSchemes = Set<String>()
    var recorded = Set<RemoteResource>()
    static let maxRecordedResources = 1000
}

/// Collects remote references and either neutralizes them or routes them through the proxy; resolves `cid:` images.
struct RemoteContentProcessor {
    let proxy: RemoteProxy?
    let allowRemote: Bool
    let inlineImages: [String: URL]

    var loadsRemote: Bool { allowRemote && proxy != nil }

    private static let pixelHints = [
        "/pixel", "pixel.gif", "pixel.png", "/beacon", "tracking", "/track/", "/track?", "/trk/", "open.gif", "/wf/open", "/o.gif",
        "email-open", "emailopen",
    ]
    private static let maxHiddenAncestors = 10
    private static let forbiddenLocalSchemes: Set<String> = ["http", "https", "javascript", "vbscript", "data"]

    func process(body: Element) throws -> RemoteContentOutcome {
        var outcome = RemoteContentOutcome()
        let inline = Dictionary(
            inlineImages.map { (Self.normalizedContentID($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        for element in try body.getAllElements().array() {
            if element.tagName().lowercased() == "img" {
                try processImage(element, inline: inline, outcome: &outcome)
            }
            if element.hasAttr("background") {
                try processBackground(element, outcome: &outcome)
            }
        }
        return outcome
    }

    private func processImage(_ image: Element, inline: [String: URL], outcome: inout RemoteContentOutcome) throws {
        let source = try image.attr("src")
        if let scheme = URLSafety.scheme(of: source) {
            if scheme == "cid" {
                try resolveContentID(source, in: image, inline: inline, outcome: &outcome)
            } else if let url = URLSafety.webURL(source) {
                let isPixel = Self.isTrackingPixel(image, url: url)
                outcome.record(RemoteResource(url: url, kind: .image, isTrackingPixel: isPixel), countPixel: isPixel)
                _ = try image.removeAttr("src")
                if let proxied = proxiedURL(for: url, outcome: &outcome) {
                    _ = try image.attr("src", proxied.absoluteString)
                } else {
                    _ = try image.attr("data-tm-remote-src", url.absoluteString)
                }
                if isPixel { _ = try image.attr("data-tm-tracking", "1") }
            }
        }
        let srcset = try image.attr("srcset")
        if !srcset.isEmpty {
            try processSrcset(srcset, in: image, outcome: &outcome)
        }
    }

    private func processSrcset(_ srcset: String, in image: Element, outcome: inout RemoteContentOutcome) throws {
        var rewritten: [String] = []
        for candidate in srcset.split(separator: ",") {
            let parts = candidate.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let first = parts.first, let url = URLSafety.webURL(first) else { continue }
            outcome.record(RemoteResource(url: url, kind: .srcset, isTrackingPixel: false), countPixel: false)
            if let proxied = proxiedURL(for: url, outcome: &outcome) {
                rewritten.append(([proxied.absoluteString] + parts.dropFirst()).joined(separator: " "))
            }
        }
        _ = try image.removeAttr("srcset")
        if rewritten.isEmpty {
            _ = try image.attr("data-tm-remote-srcset", "1")
        } else {
            _ = try image.attr("srcset", rewritten.joined(separator: ", "))
        }
    }

    private func processBackground(_ element: Element, outcome: inout RemoteContentOutcome) throws {
        guard let url = URLSafety.webURL(try element.attr("background")) else {
            _ = try element.removeAttr("background")
            return
        }
        outcome.record(RemoteResource(url: url, kind: .background, isTrackingPixel: false), countPixel: false)
        if let proxied = proxiedURL(for: url, outcome: &outcome) {
            _ = try element.attr("background", proxied.absoluteString)
        } else {
            _ = try element.removeAttr("background")
            _ = try element.attr("data-tm-remote-background", url.absoluteString)
        }
    }

    private func resolveContentID(_ source: String, in image: Element, inline: [String: URL], outcome: inout RemoteContentOutcome) throws {
        _ = try image.removeAttr("src")
        let reference = String(source.dropFirst("cid:".count))
        guard let local = inline[Self.normalizedContentID(reference)], let scheme = local.scheme?.lowercased(),
            !Self.forbiddenLocalSchemes.contains(scheme)
        else { return }
        _ = try image.attr("src", local.absoluteString)
        outcome.inlineSchemes.insert(scheme)
    }

    /// The proxy URL for a remote URL, or nil while remote content is blocked or the proxy answered with a URL
    /// that does not point back to the proxy.
    private func proxiedURL(for url: URL, outcome: inout RemoteContentOutcome) -> URL? {
        guard allowRemote, let proxy else { return nil }
        let proxied = proxy.rewrite(url)
        guard proxy.accepts(proxied) else {
            outcome.rejectedProxyURL = true
            return nil
        }
        return proxied
    }

    static func normalizedContentID(_ value: String) -> String {
        let decoded = value.removingPercentEncoding ?? value
        return decoded.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
    }

    // MARK: Tracking pixels

    private static func isTrackingPixel(_ image: Element, url: URL) -> Bool {
        let style = (try? image.attr("style")) ?? ""
        let width = dimension((try? image.attr("width")) ?? "") ?? dimension(styleValue("width", in: style) ?? "")
        let height = dimension((try? image.attr("height")) ?? "") ?? dimension(styleValue("height", in: style) ?? "")
        switch (width, height) {
        case let (width?, height?) where width <= 2 && height <= 2: return true
        case let (width?, nil) where width <= 2: return true
        case let (nil, height?) where height <= 2: return true
        default: break
        }
        if isHidden(style) { return true }
        var ancestor = image.parent()
        for _ in 0..<maxHiddenAncestors {
            guard let element = ancestor else { break }
            if isHidden((try? element.attr("style")) ?? "") { return true }
            ancestor = element.parent()
        }
        let address = url.absoluteString.lowercased()
        return pixelHints.contains { address.contains($0) }
    }

    private static func isHidden(_ style: String) -> Bool {
        styleValue("display", in: style) == "none" || styleValue("visibility", in: style) == "hidden"
    }

    /// Pixel size of `1`, `1px` or `1.0`; percentages and other units are unknown.
    private static func dimension(_ value: String) -> Double? {
        var text = value.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasSuffix("px") { text.removeLast(2) }
        return Double(text)
    }

    private static func styleValue(_ property: String, in style: String) -> String? {
        for declaration in style.split(separator: ";") {
            let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if pair.count == 2, pair[0] == property { return pair[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}

extension RemoteContentOutcome {
    fileprivate mutating func record(_ resource: RemoteResource, countPixel: Bool) {
        if recorded.insert(resource).inserted {
            if resources.count < Self.maxRecordedResources {
                resources.append(resource)
            } else {
                droppedResources = true
            }
        }
        if countPixel { trackingPixelCount += 1 }
    }
}
