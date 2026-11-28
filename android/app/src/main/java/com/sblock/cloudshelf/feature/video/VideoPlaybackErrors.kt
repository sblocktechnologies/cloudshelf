package com.sblock.cloudshelf.feature.video

import androidx.media3.common.PlaybackException

fun playbackErrorMessage(code: Int): String = when (code) {
    PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED, PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT -> "Network unavailable after bounded retries. Check the connection, then Retry. Position and pause state are retained."
    PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS -> "Server rejected the request. Check sign-in and source availability, then Retry."
    PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND -> "Source file not found. Restore the local file or refresh the library. No automatic remote substitution was made."
    PlaybackException.ERROR_CODE_IO_NO_PERMISSION -> "Source permission denied. Grant access again, then Retry."
    PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED, PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED -> "Container or embedded subtitle parsing failed. Retry or use a compatible external player. Off may not bypass an extractor-time subtitle error."
    PlaybackException.ERROR_CODE_DECODING_FAILED, PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED, PlaybackException.ERROR_CODE_DECODER_INIT_FAILED -> "Decoder failed. Open Tracks to check audio support or choose another track. Video support depends on this device. Try a compatible external player."
    PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED, PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED -> "Audio output failed. Check the audio route or choose another supported audio track, then Retry."
    else -> "Playback stopped. Retry or inspect Tracks. A subtitle fetch or renderer failure can also stop playback; no tracks were silently removed."
}
