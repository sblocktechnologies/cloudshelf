package server

import (
	"bytes"
	"context"
	"encoding/json"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const maxProbeOutput = 16 << 20

type boundedOutput struct {
	bytes.Buffer
	max int
}

func (b *boundedOutput) Write(value []byte) (int, error) {
	remaining := b.max - b.Len()
	if remaining <= 0 {
		return 0, context.Canceled
	}
	if len(value) > remaining {
		_, _ = b.Buffer.Write(value[:remaining])
		return remaining, context.Canceled
	}
	return b.Buffer.Write(value)
}

type probeOutput struct {
	Format struct {
		FormatName string            `json:"format_name"`
		Duration   string            `json:"duration"`
		Tags       map[string]string `json:"tags"`
	} `json:"format"`
	Streams []struct {
		Index              int               `json:"index"`
		CodecType          string            `json:"codec_type"`
		CodecName          string            `json:"codec_name"`
		Profile            string            `json:"profile"`
		PixelFormat        string            `json:"pix_fmt"`
		Level              int               `json:"level"`
		Width              int               `json:"width"`
		Height             int               `json:"height"`
		DisplayAspectRatio string            `json:"display_aspect_ratio"`
		Channels           int               `json:"channels"`
		Tags               map[string]string `json:"tags"`
		ID                 string            `json:"id"`
		ChannelLayout      string            `json:"channel_layout"`
		SampleRate         string            `json:"sample_rate"`
		Disposition        map[string]int    `json:"disposition"`
	} `json:"streams"`
}

func extractVideoMetadata(ffprobePath, path string) *AnimeMetadata {
	value := &AnimeMetadata{Kind: "movie", VideoStreams: []VideoStreamMetadata{}, AudioStreams: []AudioStreamMetadata{}, SubtitleStreams: []SubtitleStreamMetadata{}}
	value.Container = strings.TrimPrefix(strings.ToLower(filepath.Ext(path)), ".")
	if ffprobePath == "" {
		return value
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, ffprobePath, "-v", "error", "-show_format", "-show_streams", "-of", "json", "--", path)
	stdout, stderr := &boundedOutput{max: maxProbeOutput}, &boundedOutput{max: 64 << 10}
	cmd.Stdout, cmd.Stderr = stdout, stderr
	if cmd.Run() != nil {
		return value
	}
	var probe probeOutput
	if json.Unmarshal(stdout.Bytes(), &probe) != nil {
		return value
	}
	if duration, err := strconv.ParseFloat(probe.Format.Duration, 64); err == nil && duration > 0 {
		value.DurationSeconds = duration
	}
	if name := strings.Split(probe.Format.FormatName, ",")[0]; name != "" {
		value.Container = name
	}
	for _, stream := range probe.Streams {
		language := normalizedLanguage(stream.Tags["language"])
		var rawLanguage *string
		if raw, ok := stream.Tags["language"]; ok {
			rawLanguage = &raw
		}
		title := stream.Tags["title"]
		switch stream.CodecType {
		case "video":
			value.VideoStreams = append(value.VideoStreams, VideoStreamMetadata{Index: stream.Index, Codec: stream.CodecName, Profile: stream.Profile, PixelFormat: stream.PixelFormat, Level: stream.Level, Width: stream.Width, Height: stream.Height, DisplayAspectRatio: stream.DisplayAspectRatio, Default: stream.Disposition["default"] != 0, AttachedPicture: stream.Disposition["attached_pic"] != 0})
		case "audio":
			value.AudioStreams = append(value.AudioStreams, AudioStreamMetadata{Index: stream.Index, Codec: stream.CodecName, Language: language, Title: title, Channels: stream.Channels, Default: stream.Disposition["default"] != 0, Forced: stream.Disposition["forced"] != 0, RawLanguage: rawLanguage, LanguageKnown: true, StreamID: stream.ID, ChannelLayout: stream.ChannelLayout, SampleRate: stream.SampleRate, Profile: stream.Profile, Dispositions: stream.Disposition})
		case "subtitle":
			value.SubtitleStreams = append(value.SubtitleStreams, SubtitleStreamMetadata{Index: stream.Index, Codec: stream.CodecName, Language: language, Title: title, Default: stream.Disposition["default"] != 0, Forced: stream.Disposition["forced"] != 0, RawLanguage: rawLanguage, LanguageKnown: true, StreamID: stream.ID, Dispositions: stream.Disposition})
		}
	}
	return value
}

func normalizedLanguage(value string) string {
	value = strings.ToLower(strings.TrimSpace(value))
	parts := strings.Split(strings.ReplaceAll(value, "_", "-"), "-")
	if parts[0] == "und" || parts[0] == "zxx" {
		return ""
	}
	aliases := map[string]string{"eng": "en", "jpn": "ja", "por": "pt", "ara": "ar", "chi": "zh", "zho": "zh", "fre": "fr", "fra": "fr", "ger": "de", "deu": "de", "ita": "it", "rus": "ru", "spa": "es", "dut": "nl", "nld": "nl", "kor": "ko"}
	if alias, ok := aliases[parts[0]]; ok {
		parts[0] = alias
	}
	return strings.Join(parts, "-")
}
