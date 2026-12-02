import AVFoundation

/// The one place a remote stream becomes an asset: music, video and a book's narration.
///
/// Android's stream clients refuse every redirect and decide the bearer header for each request
/// (`MusicPlayerService.onCreate`, `VideoPlayerService`, `BookNarrationService`). `StreamLoader`
/// holds that rule here, so no player builds an `AVURLAsset` for a server address by itself.
enum StreamAsset {
    /// An asset for `url`. The token goes to the server's own origin only, decided per request,
    /// and no redirect is followed. `headers` are sent as they are: the revision pin (`If-Match`)
    /// of a direct stream. `mediaType` is the catalog's, for an answer that names none.
    static func make(_ url: URL, client: APIClient, headers: [String: String] = [:], mediaType: String? = nil) -> AVURLAsset {
        StreamLoader.asset(url: url, client: client, headers: headers, mediaType: mediaType)
    }
}
