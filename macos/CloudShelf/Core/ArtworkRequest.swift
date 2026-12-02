import Foundation

/// The rules for an artwork request, from Android's `ArtworkRequest.kt` and `ArtworkRequestAuth.kt`.
nonisolated enum ArtworkRequest {
    /// Whether the server versions this URL: an `artworkRevision` of 32 hex digits on an asset,
    /// a first page or a notebook cover. Such a URL never shows other bytes, so its image can
    /// stay on disk for good. Any other URL could go stale there.
    static func isVersionedArtwork(_ url: String?) -> Bool {
        guard let url, let parts = URLComponents(string: url), ["http", "https"].contains(parts.scheme?.lowercased()),
              parts.host?.isEmpty == false,
              let revision = parts.queryItems?.first(where: { $0.name == "artworkRevision" })?.value else { return false }
        return matches(revision, #"[a-f0-9]{32}"#)
            && matches(parts.percentEncodedPath, #"/api/v1/(items/[^/]+/(assets/[^/]+/[0-9]+|pages/0)|notebooks/[^/]+/cover)"#)
    }

    static func isVersionedArtwork(_ url: URL?) -> Bool {
        isVersionedArtwork(url?.absoluteString)
    }

    /// A versioned image is read from the disk cache with no request, even offline. Other
    /// artwork is always fetched, and only the decoded image is kept in memory. Reader pages
    /// are not artwork (Android reads them outside its image loader), so they keep HTTP's rules.
    static func cachePolicy(for url: URL) -> URLRequest.CachePolicy {
        if isVersionedArtwork(url) { return .returnCacheDataElseLoad }
        let isReaderPage = matches(URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? "",
                                   #"/api/v1/items/[^/]+/pages/[0-9]+"#)
        return isReaderPage ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData
    }

    /// The bearer header for an artwork URL, only when it has the server's origin: the same
    /// scheme (http or https), host and effective port. Artwork URLs come from server data, so
    /// the token must not follow one to another host.
    static func authorizationHeader(baseURL: String, token: String?, artworkURL: String) -> String? {
        guard let token = token.nonBlank, let base = URL(string: baseURL),
              let artwork = URL(string: artworkURL, relativeTo: base)?.absoluteURL,
              let scheme = base.scheme?.lowercased(), ["http", "https"].contains(scheme),
              artwork.scheme?.lowercased() == scheme,
              let host = base.host?.lowercased(), !host.isEmpty, artwork.host?.lowercased() == host,
              effectivePort(base) == effectivePort(artwork) else { return nil }
        return "Bearer \(token)"
    }

    private static func effectivePort(_ url: URL) -> Int {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    /// Whether the whole of `text` matches `pattern`.
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
    }
}

nonisolated extension APIClient {
    /// A request for an image: cached by `ArtworkRequest.cachePolicy`, and with the token only
    /// for the server's own origin.
    func artworkRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = ArtworkRequest.cachePolicy(for: url)
        let authorization = ArtworkRequest.authorizationHeader(baseURL: config.baseURL.absoluteString, token: config.token,
                                                               artworkURL: url.absoluteString)
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return request
    }
}
