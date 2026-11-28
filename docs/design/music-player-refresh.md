# Music player refresh plan

Drafted 17 October 2026 from a code inventory of the Android app, the Go server, and the `/music/` web player. Revised the same day after owner feedback: transport reliability first, Cast dropped, Android Auto kept. All seven phases were built the same night; see the [review record](../review/music-refresh-20261017.md) for what was checked and what still needs the device.

## Where it stands

The foundation is solid: albums as jewel cases on the shelves, a Media3 background service with authenticated streaming, verified offline downloads, and favorites, playlists, and history synced through the server. The listening layer is what feels simple:

- Now Playing is text buttons. No artwork, seek bar, elapsed time, or artist line. Shuffle and repeat do not show their state.
- The mini player has no previous button and no progress.
- Every play replaces the queue. The queue cannot be edited, and there is no play next or add to queue.
- Position is saved every 15 seconds but never restored.
- There are no artist, genre, or playlist screens. Favorites and history rows cannot be played as a list. Add to playlist goes to the first playlist that lacks the track, with no picker.
- Playlist edits need the server, so they fail offline.
- The engine has no gapless configuration, crossfade, equalizer, loudness normalization, sleep timer, or speed control. Unplugging headphones does not pause.
- Nothing for Android Auto, Wear, Cast, or a transport widget. No lyrics anywhere.

The library is 69 MP3 tracks in 13 albums by 10 artists, so the plan favors listening quality over large-library tooling.

## Why play and pause feel bad today

The main complaint is that the transport controls are unreliable. The code explains it:

- **The button lies while buffering.** The play and pause state comes from `isPlaying`, which is false until audio is actually flowing. Over a VPN a track takes a moment to buffer, so after tapping Play the button still says Play. A second tap pauses the track that was about to start. The button should follow `playWhenReady`, which is what every Media3 control does.
- **Play does nothing after the end or after an error.** When a queue has finished, `play()` on an ended player does not restart it. After a network error the player drops to idle and `play()` without `prepare()` is a no-op. In both cases the button is dead and the user has to pick an album again.
- **Taps are dropped before the controller connects.** Each mini player and Now Playing instance builds its own `MediaController` asynchronously. Until it connects, every tap is `controller?.play()` on null, which is silently ignored.
- **Every play restarts.** Play album, Play on a track row, and the shelf all send a fresh queue to the service and start from zero, even when that album or track is already playing. Tapping the playing track should pause it, and tapping another track of the current album should jump to it.
- **No feedback.** There is no buffering indicator, no progress, no error message, and no disabled state. Nothing tells the user whether a tap registered.
- **Queue commands go through `startService` intents.** That works from the foreground activity but is the wrong channel for a connected controller, and from the background it can throw on Android 8 and later.
- **Headphone unplug keeps playing** because becoming-noisy handling is not enabled.

Phase 1 fixes all of these before any new screen is drawn.

## Principles

- Keep the physical identity. Albums stay jewel cases on the shelf; Now Playing should feel like the disc is in the player.
- Android first, web parity second. The web player gets the same server features but not every screen.
- The server stays a file server plus state store. Add metadata (loudness, lyrics) at scan time rather than live processing. No transcoding unless a format fails on the device.
- Offline first, as with everything else in the app: every mutation lands in Room before the network.
- Each phase ships to a test phone on its own and is checked with audible playback.

## Phase 1: Rock-solid transport

The whole phase is about one thing: every tap on play, pause, previous, next, seek, or a track row does the obvious thing, immediately, every time.

- **One player state for the app.** A single `MediaController` held by the application, exposed as a state flow of what the UI needs: current item, should-show-play, buffering, position, duration, shuffle, repeat, has previous and next, and the last error. Position ticks at 250 ms while playing. The mini player, Now Playing, the album screen, and the widget all read this one state, so they never disagree.
- **Play and pause done right.** The button shows Pause as soon as the player intends to play, with a thin buffering ring until audio flows. The tap handler follows Media3's own rule: idle means prepare and play, ended means seek to the start and play, otherwise toggle. Controls are disabled with a placeholder until the controller connects, which takes well under a second, so a tap is never silently dropped.
- **Context-aware play.** Tapping the playing track pauses it. Tapping a track that is already in the queue jumps to it. Tapping anything else replaces the queue. Play album on the album that is already playing resumes it rather than restarting it. The shelf and the widget behave the same way.
- **Errors you can see and recover from.** A stream error shows a snackbar with the reason and a Retry, retries once automatically for network errors, and leaves the queue in place so Play simply tries again.
- **Queue commands through the controller.** The activity sends queues with `setMediaItems` on the connected controller instead of `startService` intents. The intent path remains only for the widget, which starts the service in the foreground.
- **Engine basics.** Gapless playback from MP3 encoder delay and padding, pause when headphones become noisy, the network wake mode for streaming, and the service kept alive through app swipe-away while playing.
- **Resume.** The last queue and position are restored on service start, so after a reboot the mini player shows where you left off. The saved audio progress is read back for cross-device resume.
- **Checks.** Unit tests for the play and pause rule, context-aware play, and queue restore. On a phone with sound on: tap Play then Pause within half a second of each other on a streamed track; play to the end of a queue then tap Play; drop Wi-Fi mid-track, reconnect, tap Retry; lock-screen and notification controls; Bluetooth play, pause, and skip; unplug wired headphones; swipe the app away while playing; reboot and reopen.

Risk: low. Mostly Media3 wiring and one state holder. About two sessions.

## Phase 1b: Now Playing and the queue

- **Now Playing screen.** Full-bleed album art with the disc motif, title, artist, album, a seek bar with elapsed and remaining time, previous, play and pause, next, and shuffle and repeat buttons that show their state. Swipe down to dismiss, swipe the art to skip. A favorite toggle and an overflow with Go to album, Go to artist, Add to playlist, and Sleep timer.
- **Mini player.** Artwork, title, artist, a thin progress line, previous, play and pause, next. Swipe to dismiss stops playback.
- **Queue.** A bottom sheet from Now Playing with the current queue, drag to reorder, swipe to remove, Clear, and a Save as playlist action. Play next and Add to queue on every track row, album, playlist, and the favorites list.
- **Checks.** Instrumented test for the queue sheet. On a phone: seek by dragging, reorder while playing, play next from an album screen.

Risk: low. About two sessions.

## Phase 2: Browsing

- **Artist screen.** Artist art as the backdrop (the server already publishes the artist folder poster), album grid, and a Play all and Shuffle all for the artist.
- **Playlist screen.** Cover mosaic from the first four album covers, track rows with reorder, Play, Shuffle, rename and delete. Favorites becomes a playlist-shaped screen that plays.
- **Add to playlist picker.** A sheet listing playlists with a New playlist row, replacing the first-free-playlist button.
- **Music home.** Replace the single Music library list with sections: Recently played, Albums, Artists, Playlists, Genres. Sort by title, artist, year, or recently added. Search stays the global search.
- **Offline playlist edits.** Queue create, rename, delete, and reorder as pending mutations like favorites already are, flushed on the next refresh.
- **Checks.** Instrumented test for the picker and playlist reorder. Offline edit then reconnect on a phone.

Risk: low. About three sessions. The server needs nothing new.

## Phase 3: Sound

- **Loudness normalization.** At scan time the server measures EBU R128 integrated loudness per track and per album with the ffmpeg it already uses for video, and publishes `media.music.loudness` (track and album gain in dB, true peak). Android applies album gain when playing an album and track gain otherwise through Media3's volume, with a ceiling against clipping. The web player applies the same gain.
- **Equalizer.** Android `Equalizer` and `BassBoost` audio effects attached to the ExoPlayer audio session, a ten-band screen with presets, saved per device.
- **Sleep timer.** End of track or a duration, fading out over the last ten seconds.
- **Playback speed** with pitch preserved, for podcasts and audiobooks in the library.
- **Crossfade.** Media3 has no built-in crossfade. It needs a second player instance and a hand-off, which conflicts with gapless and with the media session. Treat as optional. Build it only if it is still wanted after hearing gapless.
- **Checks.** Server tests on loudness extraction with fixture files. Audible A and B on a phone between a quiet and a loud album.

Risk: medium for loudness (scan time grows, needs a cache keyed by file hash) and high for crossfade. About three sessions without crossfade.

## Phase 4: Beyond the phone screen

- **MediaLibraryService.** Convert the service to Media3's library service with a browse tree: Recently played, Albums, Artists, Playlists, Favorites. This is what Android Auto, Wear OS, and Assistant use. Voice play by album or artist works from the same tree.
- **Transport widget.** A home screen widget with artwork, title, previous, play and pause, next, fed by the session. The existing recently opened widgets stay.
- **Cast** is out: there is no Cast receiver to test with.
- **Checks.** With no car head unit to test with, Android Auto is verified with Google's Desktop Head Unit on a computer against a phone, which exercises the browse tree, playback, and voice intents. That is what Google reviews against too.

Risk: medium for the library service conversion. About three sessions.

## Phase 5: Lyrics

- Server reads embedded lyrics tags (USLT and SYLT) and `.lrc` sidecars beside the track, publishes them through a music lyrics route with timing when present, and advertises a `music-lyrics` capability.
- Now Playing gets a Lyrics panel: synced lines scroll with playback and are tappable to seek. Plain lyrics scroll freely.
- A tool script fetches lyrics for the existing 69 tracks from an approved source and writes `.lrc` files into the library, recorded like artwork sources.
- Risk: low. Two sessions.

## Phase 6: Formats and the web player

- Validate FLAC, Opus, AAC, and AIFF on a phone. Add Media3's FLAC decoder extension if device support is uneven. If a format still fails, add one server fallback: an ffmpeg transcode to AAC on request, cached by hash, mirroring the video HLS fallback. Only when needed.
  Result, 18 October: MP3, FLAC, Opus, AAC, and WAV play on a foldable test phone; AIFF fails at the container level because Media3 has no AIFF extractor. The library has no AIFF tracks, so the server fallback waits until one exists.
- Web player: seek bar polish, a proper playlist editor instead of prompts, shuffle without repeats, loudness gain, lyrics panel, and an audio cache in the service worker for favorites.
- About two sessions.

## Order

1. Rock-solid transport.
2. Now Playing and the queue.
3. Browsing.
4. Sound, without crossfade.
5. Lyrics.
6. Beyond the phone screen (Android Auto, widget).
7. Formats and web.

Phase 1 is the fix for what feels bad today. Phases 2 and 3 turn the player into a complete one. Phases 4 to 6 are what make it feel robust. Each phase gets its own review record and a build on a test phone.

## Decisions

Settled on 17 October: Cast is out. Android Auto is in, tested with the Desktop Head Unit. The rest of the plan stands as written.

Still open, none of them blocking phase 1:

- Crossfade: want it, or is gapless enough?
- Lyrics source: which service, or only embedded and hand-written files?
- Equalizer: a full ten-band screen or just loudness normalization and a bass control?
