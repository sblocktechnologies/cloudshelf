# Video architecture

## Catalog

An `anime` library is path-backed. The scanner accepts MKV, MP4, M4V, and WebM primary files and ignores AppleDouble names. Exact-basename SRT, VTT, and ASS files are attached as subtitle files; ambiguous subtitles are logged and omitted. Source files are only opened for hashing, probing, and delivery.

Series and season IDs are deterministic from the frozen library ID and relative series layout. `Show (Year) {provider-id}/Season NN/Show - SxxEyy` supplies conservative fallback identity. A conflicting season directory and filename does not become an episode. Adjacent JSON may supply explicit descriptive and ordering metadata. Optional ffprobe output is bounded and maps container duration plus separate video, audio, and subtitle stream records, including language and disposition.

## Delivery

The canonical primary-file endpoint remains the direct authenticated HTTP Range source. A playback descriptor tells clients the direct URL and whether HLS compatibility playback is available. FFmpeg is optional and operator supplied.

HLS generation runs with a fixed argument vector through `exec.CommandContext`, never a shell. There are two profiles: `h264-aac-fmp4-v3` for browsers and Android, which transcodes anything that is not H.264, and `apple-copy-fmp4-v4` for AVFoundation, which copies HEVC and H.264 video and AAC, AC-3 and E-AC-3 audio and adds WebVTT subtitle renditions (ASS reduced to plain dialogue by `assToVTT`). Jobs use a source SHA-256 and compatibility-profile cache key, coalesce concurrent requests for the same revision, obey a configured concurrency semaphore and timeout, and publish a completed temporary directory by rename. Generation is progressive: the master playlist (with subtitle renditions, extracted in a short first pass) is written before FFmpeg starts, and FFmpeg writes EVENT playlists and renames each segment into place when complete (`-hls_flags temp_file`). While the job runs, requests are served from its temporary directory: the master at once, a media playlist once it lists two segments, and a segment or initialization file only once its playlist lists it. Every media playlist of a job declares one EXT-X-TARGETDURATION decided before FFmpeg starts (7 s for the transcode, whose keyframes are forced every 6 s; 6 s plus the longest keyframe gap from an ffprobe packet scan for copied video), because players following a growing playlist reject a changing target duration. Growing playlists are `no-store`; the published directory replaces the temporary one atomically and is cached as before. A failed or timed-out job publishes nothing. Players start a growing (live-looking) playlist near its newest segment, so the Mac app seeks to the resume point or to zero once the item is ready and the web player sets hls.js `startPosition` to 0; seeking past what has been generated waits or clamps to the newest segment until FFmpeg catches up. Converted audio uses a standard stereo or 5.1 layout, because AVFoundation rejects AAC with the unknown layout FFmpeg gives converted AC-3 5.1(side). Only known playlist, initialization, and segment names are served. Requests authenticate normally and must carry the current catalog SHA-256. Cache cleanup enforces age and total byte limits without following output symlinks.

H.264/AAC is copied when already compatible. Other first video/audio streams are converted to the H.264/AAC compatibility profile. Original media is never overwritten. External VTT is delivered directly and bounded SRT is converted to WebVTT. Embedded SRT, WebVTT, ASS, and SSA text streams are exposed as explicit plain-text WebVTT compatibility tracks through a bounded FFmpeg conversion. Bitmap subtitles are omitted rather than flattened.

## State and clients

SQLite schema 6 adds one revisioned progress row per video item, a 500-item history, and optional series favorites. Foreign keys remove item state after catalog deletion. Series favorites are pruned against current anime metadata after scans. Writes validate the current item and primary SHA-256, finite bounded times, optional prior revision, and bounded JSON.

The `/video/` application keeps its bearer token in session storage and sends it to its same-origin service worker for media requests. It groups series, seasons, and episodes before selecting direct or HLS delivery. Desktop Media Source playback uses vendored hls.js 1.6.13; its license is shipped beside the minified source and the npm SHA-512 was verified as `84d1338d93477f96c5ad436f752e3fd518c86a7b89eacce958d7d3697e48e967c6ca7597193ecafd840b62d7a64af144c7378c760744e12b3254b25b7793dc64`. Android Room schema 8 caches dedicated anime metadata and dirty watch-state rows. A single `VideoPlayerService` owns Media3 playback and the MediaSession; `VideoPlayerActivity` only connects a controller and PlayerView.

Playback is streaming-first. No full video download cache is included. Catalog and watch state remain available from Room while offline.

## Deployment

Configure absolute ffprobe and FFmpeg paths plus an absolute cache directory. Start with one concurrent transcode, a 20 GiB cache, 72 hour maximum age, and a two hour process timeout. The capability response reports probe and HLS availability without executable paths or credentials.

Before replacing Plex Anime, copy rather than move the source tree, exclude AppleDouble files, and compare relative-path, byte-size, and SHA-256 manifests. Freeze the CloudShelf library ID and destination layout before scanning. Keep Plex data, the original media tree, and rollback manifests read-only until representative direct, HLS, subtitle, watch-state, web, and Android checks are accepted.
