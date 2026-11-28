#!/usr/bin/env bash
# Generate synthetic test media only. Never pass a library media path to this script.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
output="$root/android/app/src/androidTest/assets/playback"
mkdir -p "$output"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
printf '1\n00:00:00,000 --> 00:00:12,000\nBonjour café\n' > "$work/full.srt"
printf '1\n00:00:00,000 --> 00:00:12,000\nTraduction B\n' > "$work/alternate.srt"
printf '[Script Info]\nScriptType: v4.00+\nPlayResX: 320\nPlayResY: 180\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,Arial,18,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,8,10,10,10,1\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:00.00,0:00:12.00,Default,,0,0,0,,Panneau\n' > "$work/signs.ass"
ffmpeg -nostdin -hide_banner -loglevel error -y \
  -f lavfi -i 'color=c=0x19374d:s=320x180:r=24:d=12' -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=12' \
  -i "$work/full.srt" -i "$work/alternate.srt" -i "$work/signs.ass" \
  -map 0 -map 1 -map 1 -map 2 -map 3 -map 4 -c:v libx264 -profile:v baseline -pix_fmt yuv420p -c:a aac -b:a 32k -c:s copy \
  -metadata:s:a:0 language=jpn -metadata:s:a:0 title='Main mix' -disposition:a:0 default \
  -metadata:s:a:1 language=fra -metadata:s:a:1 title='Dub B' -disposition:a:1 0 \
  -metadata:s:s:0 language=fra -metadata:s:s:0 title='Release A Full Subtitles' -disposition:s:0 0 \
  -metadata:s:s:1 language=fra -metadata:s:s:1 title='Release B SDH' -disposition:s:1 hearing_impaired \
  -metadata:s:s:2 language=fra -metadata:s:s:2 title='Signs/Songs' -disposition:s:2 default+forced \
  "$output/simple.mkv"
ffprobe -v error -show_streams -of json "$output/simple.mkv" > "$output/simple-probe.json"
cp "$work/signs.ass" "$output/sidecar.ass"
cp "$work/full.srt" "$output/sidecar.srt"
