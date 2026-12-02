import AVFoundation
import UniformTypeIdentifiers

/// Plays a server stream with Android's rules for the bearer token: it is decided for every
/// request of the asset, it goes to the server's own origin only, and no redirect is followed.
///
/// AVFoundation given plain header fields sends them on every request it makes and follows
/// redirects by itself. So the players hand it an asset with a private URL scheme instead, and
/// this loader answers its requests:
///
/// - A file (music, narration audio, a video played directly): each byte range is fetched by
///   `StreamSession`, which refuses redirects, and passed on.
/// - An HLS playlist: fetched the same way, with every address inside it kept on the private
///   scheme, so child playlists come back here.
/// - An HLS segment, key or subtitle: AVFoundation must fetch these itself, with the header fields
///   of the asset. It is sent to the real address only when that is on the server's own origin.
///   One on another origin is refused, because the token would go with it. This step cannot
///   refuse a redirect: what AVFoundation does with one is not known.
///
/// Use `StreamLoader.asset(url:client:headers:)` in place of `AVURLAsset(url:options:)`. A failed
/// request ends the item with an error whose HTTP status `StreamLoader.httpStatus(of:)` returns,
/// because the item's error log has no entry for a request AVFoundation did not make. An asset on
/// the private scheme cannot be sent to an AirPlay video receiver.
nonisolated final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// `http` becomes `cloudshelf-http`, `https` becomes `cloudshelf-https`.
    static let schemePrefix = "cloudshelf-"
    static let errorDomain = "CloudShelfStream"
    /// A failed request's error code is this plus the HTTP status. AVFoundation passes on the low
    /// 16 bits of the code and not the domain, so the code alone must say what it is.
    static let statusCodeBase = 21_000

    private let config: ServerConfig
    private let headers: [String: String]
    private let isPlaylist: Bool
    /// The media type the catalog names for the file, used when the server's answer names none the system knows.
    private let mediaType: String?
    private let session: StreamSession

    private init(config: ServerConfig, headers: [String: String], isPlaylist: Bool, mediaType: String?, session: StreamSession) {
        self.config = config
        self.headers = headers
        self.isPlaylist = isPlaylist
        self.mediaType = mediaType
        self.session = session
    }

    /// The asset for a stream. `headers` are the asset's own, such as `If-Match`: they ride on
    /// every request. The bearer token is added by the rule above. A local file, or a run with no
    /// server, gets a plain asset.
    static func asset(url: URL, client: APIClient?, headers: [String: String] = [:], mediaType: String? = nil,
                      session: StreamSession = .shared) -> AVURLAsset {
        guard let client, let wrapped = wrap(url) else { return AVURLAsset(url: url) }
        let playlist = isPlaylist(url)
        let loader = StreamLoader(config: client.config, headers: headers, isPlaylist: playlist, mediaType: mediaType, session: session)
        // AVFoundation takes the headers of the segments it fetches itself from the asset only.
        let own = requestHeaders(for: url, config: client.config, extra: headers)
        let asset = playlist && !own.isEmpty ? AVURLAsset(url: wrapped, options: ["AVURLAssetHTTPHeaderFieldsKey": own]) : AVURLAsset(url: wrapped)
        asset.resourceLoader.setDelegate(loader, queue: session.queue)
        // The resource loader holds its delegate weakly.
        objc_setAssociatedObject(asset, &ownerKey, loader, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    private nonisolated(unsafe) static var ownerKey: UInt8 = 0

    /// The private-scheme form of an HTTP address, or nil for anything else.
    static func wrap(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var parts = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = schemePrefix + scheme
        return parts.url
    }

    /// The real address behind a private-scheme one.
    static func unwrap(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme.hasPrefix(schemePrefix),
              var parts = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: false) else { return nil }
        let real = String(scheme.dropFirst(schemePrefix.count))
        guard real == "http" || real == "https" else { return nil }
        parts.scheme = real
        return parts.url
    }

    static func isPlaylist(_ url: URL) -> Bool { url.pathExtension.lowercased() == "m3u8" }

    /// The headers of one request: the asset's own, and the bearer token only for the server's origin.
    static func requestHeaders(for url: URL, config: ServerConfig, extra: [String: String]) -> [String: String] {
        var result = extra.filter { $0.key.caseInsensitiveCompare("Authorization") != .orderedSame }
        if APIClient.sameOrigin(url, config.baseURL), !config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result["Authorization"] = "Bearer \(config.token)"
        }
        return result
    }

    /// Keeps every address in a playlist on the private scheme. Relative ones already resolve
    /// against the playlist's own private address.
    static func rewrite(playlist text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                return line.replacingOccurrences(of: "URI=\"(https?)://", with: "URI=\"\(schemePrefix)$1://", options: [.regularExpression, .caseInsensitive])
            }
            let lower = trimmed.lowercased()
            return lower.hasPrefix("http://") || lower.hasPrefix("https://") ? schemePrefix + trimmed : line
        }
        .joined(separator: "\n")
    }

    /// The HTTP status behind a failed item, when this loader made the request that failed.
    static func httpStatus(of error: (any Error)?) -> Int? {
        var next = error as NSError?
        var depth = 0
        while let current = next, depth < 8 {
            if (100..<600).contains(current.code - statusCodeBase) { return current.code - statusCodeBase }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return nil
    }

    static func statusError(_ status: Int) -> NSError {
        NSError(domain: errorDomain, code: statusCodeBase + status, userInfo: [NSLocalizedDescriptionKey: "CloudShelf returned HTTP \(status)"])
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let asked = loadingRequest.request.url, let real = Self.unwrap(asked) else { return false }
        var request = URLRequest(url: real)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (name, value) in Self.requestHeaders(for: real, config: config, extra: headers) { request.setValue(value, forHTTPHeaderField: name) }
        if isPlaylist, !Self.isPlaylist(real) {
            // A segment: AVFoundation reads media data from HTTP addresses only, and sends the asset's headers there.
            guard APIClient.sameOrigin(real, config.baseURL) else {
                loadingRequest.finishLoading(with: URLError(.userAuthenticationRequired))
                return true
            }
            loadingRequest.redirect = request
            loadingRequest.response = HTTPURLResponse(url: asked, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": real.absoluteString])
            loadingRequest.finishLoading()
            return true
        }
        if !isPlaylist, let data = loadingRequest.dataRequest {
            let start = data.currentOffset
            if data.requestsAllDataToEndOfResource {
                request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else {
                request.setValue("bytes=\(start)-\(data.requestedOffset + Int64(data.requestedLength) - 1)", forHTTPHeaderField: "Range")
            }
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        session.start(request, for: loadingRequest, playlist: isPlaylist, mediaType: mediaType)
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        session.cancel(loadingRequest)
    }
}

/// Makes the requests of every `StreamLoader`. It follows no redirect, as Android's Media3
/// clients are built with `followRedirects(false)`: the request ends with the 3xx answer and
/// the item fails with that status.
nonisolated final class StreamSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = StreamSession()

    /// A playlist larger than this is refused.
    static let maxPlaylistBytes = 8 << 20

    private final class Pending {
        let request: AVAssetResourceLoadingRequest
        let playlist: Bool
        let mediaType: String?
        /// Bytes to drop first, when the server answered a Range request with the whole file.
        var skip: Int64 = 0
        var body = Data()
        var failure: (any Error)?
        let task: URLSessionTask

        init(request: AVAssetResourceLoadingRequest, playlist: Bool, mediaType: String?, task: URLSessionTask) {
            self.request = request
            self.playlist = playlist
            self.mediaType = mediaType
            self.task = task
        }
    }

    /// Loader calls and session calls all run here, so the table below needs no lock.
    let queue = DispatchQueue(label: "com.sblock.cloudshelf.stream")
    private var session: URLSession!
    private var pending: [Int: Pending] = [:]

    static var defaultConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        return configuration
    }

    init(configuration: URLSessionConfiguration = StreamSession.defaultConfiguration) {
        super.init()
        let operations = OperationQueue()
        operations.underlyingQueue = queue
        operations.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)
    }

    fileprivate func start(_ request: URLRequest, for loadingRequest: AVAssetResourceLoadingRequest, playlist: Bool, mediaType: String?) {
        let task = session.dataTask(with: request)
        pending[task.taskIdentifier] = Pending(request: loadingRequest, playlist: playlist, mediaType: mediaType, task: task)
        task.resume()
    }

    fileprivate func cancel(_ loadingRequest: AVAssetResourceLoadingRequest) {
        guard let id = pending.first(where: { $0.value.request === loadingRequest })?.key else { return }
        pending.removeValue(forKey: id)?.task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let entry = pending[dataTask.taskIdentifier] else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else {
            entry.failure = (response as? HTTPURLResponse).map { StreamLoader.statusError($0.statusCode) } ?? URLError(.badServerResponse)
            completionHandler(.cancel)
            return
        }
        if !entry.playlist {
            if let info = entry.request.contentInformationRequest {
                info.contentType = Self.contentType(mime: http.mimeType, pathExtension: http.url?.pathExtension, fallback: entry.mediaType)
                info.contentLength = Self.totalLength(http)
                info.isByteRangeAccessSupported = http.statusCode == 206 || http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes"
            }
            // The whole file came back, so the bytes before the asked offset are dropped.
            if http.statusCode == 200, let data = entry.request.dataRequest { entry.skip = data.currentOffset }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let entry = pending[dataTask.taskIdentifier], entry.failure == nil else { return }
        if entry.playlist {
            entry.body.append(data)
            if entry.body.count > Self.maxPlaylistBytes {
                entry.failure = URLError(.dataLengthExceedsMaximum)
                dataTask.cancel()
            }
            return
        }
        var chunk = data
        if entry.skip > 0 {
            let dropped = min(Int64(chunk.count), entry.skip)
            entry.skip -= dropped
            chunk = chunk.dropFirst(Int(dropped))
        }
        if !chunk.isEmpty { entry.request.dataRequest?.respond(with: Data(chunk)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let entry = pending.removeValue(forKey: task.taskIdentifier) else { return }
        if let failure = entry.failure ?? error {
            entry.request.finishLoading(with: failure)
            return
        }
        if entry.playlist {
            let text = StreamLoader.rewrite(playlist: String(decoding: entry.body, as: UTF8.self))
            entry.request.contentInformationRequest?.contentType = "public.m3u-playlist"
            entry.request.dataRequest?.respond(with: Data(text.utf8))
        }
        entry.request.finishLoading()
    }

    /// The uniform type AVFoundation wants: from the answer's media type, else the file extension,
    /// else the type the catalog names. An answer that is not sound or picture has none, so a
    /// sign-in page sent in place of a recording never plays.
    static func contentType(mime: String?, pathExtension: String?, fallback: String?) -> String? {
        func media(_ type: UTType?) -> String? { type.flatMap { $0.conforms(to: .audiovisualContent) ? $0.identifier : nil } }
        if let mime, mime != "application/octet-stream", let type = UTType(mimeType: mime) {
            return type.conforms(to: .text) || type.conforms(to: .html) ? nil : type.identifier
        }
        if let pathExtension, !pathExtension.isEmpty, let known = media(UTType(filenameExtension: pathExtension)) { return known }
        if let fallback = fallback?.trimmingCharacters(in: .whitespaces), !fallback.isEmpty, let known = media(UTType(mimeType: fallback)) { return known }
        return mime.flatMap { UTType(mimeType: $0)?.identifier }
    }

    /// The length of the whole file: the total in `Content-Range`, else the body's length.
    private static func totalLength(_ response: HTTPURLResponse) -> Int64 {
        if response.statusCode == 206, let range = response.value(forHTTPHeaderField: "Content-Range"),
           let total = range.split(separator: "/").last.flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) }) {
            return total
        }
        return max(response.expectedContentLength, 0)
    }
}
