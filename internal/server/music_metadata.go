package server

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/dhowden/tag"
	"github.com/tcolgate/mp3"
)

const embeddedMusicCover = "cloudshelf:embedded-music-cover"

func extractMusicMetadata(path string) embeddedMetadata {
	artistFallback, albumFallback := musicPathFallback(path)
	value := &MusicMetadata{
		Artist: artistFallback,
		Album:  albumFallback,
		Codec:  musicCodec(path),
	}
	result := embeddedMetadata{}
	if metadata, err := readMusicTags(path); err == nil {
		value.Artist = firstValue(metadata.Artist(), artistFallback)
		value.Album = firstValue(metadata.Album(), albumFallback)
		value.AlbumArtist = strings.TrimSpace(metadata.AlbumArtist())
		value.ArtistSort = musicRawString(metadata.Raw(), "TSOP", "ARTISTSORT", "ARTIST SORT")
		value.AlbumSort = musicRawString(metadata.Raw(), "TSOA", "ALBUMSORT", "ALBUM SORT")
		value.TrackNumber, value.TrackTotal = metadata.Track()
		value.DiscNumber, value.DiscTotal = metadata.Disc()
		value.Year = metadata.Year()
		value.Date = musicRawString(metadata.Raw(), "TDRC", "DATE", "YEAR", "©day")
		value.Genres = splitTags(metadata.Genre())
		switch metadata.FileType() {
		case tag.ALAC:
			value.Codec = "alac"
		case tag.M4A, tag.M4B, tag.M4P:
			value.Codec = "aac"
		}
		result.Title = strings.TrimSpace(metadata.Title())
		result.embeddedCover = metadata.Picture() != nil && len(metadata.Picture().Data) > 0
		result.lyrics = embeddedLyricsText(metadata)
	}
	if value.Date == "" && value.Year != 0 {
		value.Date = strconv.Itoa(value.Year)
	}
	value.DurationSeconds = musicDuration(path)
	setMusicGrouping(value)
	result.Media.Music = value
	return result
}

func musicPathFallback(path string) (artist, album string) {
	albumDir := filepath.Dir(path)
	album = filepath.Base(albumDir)
	artist = filepath.Base(filepath.Dir(albumDir))
	if album == "." || album == string(filepath.Separator) || album == "" {
		album = "Unknown Album"
	}
	if artist == "." || artist == string(filepath.Separator) || artist == "" {
		artist = "Unknown Artist"
	}
	return artist, album
}

func musicRawString(raw map[string]interface{}, keys ...string) string {
	for _, wanted := range keys {
		for key, rawValue := range raw {
			if !strings.EqualFold(strings.TrimSpace(key), wanted) {
				continue
			}
			switch value := rawValue.(type) {
			case string:
				return strings.TrimSpace(value)
			case []string:
				if len(value) > 0 {
					return strings.TrimSpace(value[0])
				}
			case fmt.Stringer:
				return strings.TrimSpace(value.String())
			}
		}
	}
	return ""
}

func setMusicGrouping(value *MusicMetadata) {
	groupArtist := firstValue(value.AlbumArtist, value.Artist, "Unknown Artist")
	value.Artist = firstValue(value.Artist, groupArtist)
	value.Album = firstValue(value.Album, "Unknown Album")
	value.ArtistID = stableID("music-artist", strings.ToLower(groupArtist))
	value.AlbumID = stableID("music-album", value.ArtistID+"\x00"+strings.ToLower(value.Album))
}

func musicCodec(path string) string {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".mp3":
		return "mp3"
	case ".flac":
		return "flac"
	case ".m4a":
		return ""
	case ".aac":
		return "aac"
	case ".ogg":
		return oggCodec(path)
	case ".opus":
		return "opus"
	case ".wav":
		return "pcm"
	case ".aif", ".aiff":
		return "pcm"
	default:
		return ""
	}
}

func readMusicTags(path string) (tag.Metadata, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	metadata, tagErr := tag.ReadFrom(file)
	_ = file.Close()
	if tagErr == nil {
		return metadata, nil
	}
	ext := strings.ToLower(filepath.Ext(path))
	if ext != ".wav" && ext != ".aif" && ext != ".aiff" {
		return nil, tagErr
	}
	data, err := embeddedID3Chunk(path, ext == ".wav")
	if err != nil {
		return nil, tagErr
	}
	return tag.ReadFrom(bytes.NewReader(data))
}

func embeddedID3Chunk(path string, littleEndian bool) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	if _, err = file.Seek(12, io.SeekStart); err != nil {
		return nil, err
	}
	for {
		header := make([]byte, 8)
		if _, err = io.ReadFull(file, header); err != nil {
			return nil, err
		}
		var size uint32
		if littleEndian {
			size = binary.LittleEndian.Uint32(header[4:])
		} else {
			size = binary.BigEndian.Uint32(header[4:])
		}
		if strings.EqualFold(string(header[:4]), "ID3 ") {
			if size == 0 || size > 16<<20 {
				return nil, fmt.Errorf("embedded ID3 tag has invalid size")
			}
			data := make([]byte, size)
			_, err = io.ReadFull(file, data)
			return data, err
		}
		if _, err = file.Seek(int64(size+(size&1)), io.SeekCurrent); err != nil {
			return nil, err
		}
	}
}

func embeddedMusicPicture(path string) ([]byte, string, error) {
	metadata, err := readMusicTags(path)
	if err != nil {
		return nil, "", err
	}
	picture := metadata.Picture()
	if picture == nil || len(picture.Data) == 0 {
		return nil, "", os.ErrNotExist
	}
	mimeType := picture.MIMEType
	if mimeType == "" {
		switch strings.ToLower(picture.Ext) {
		case "png":
			mimeType = "image/png"
		case "webp":
			mimeType = "image/webp"
		default:
			mimeType = "image/jpeg"
		}
	}
	return picture.Data, mimeType, nil
}

func musicDuration(path string) float64 {
	ext := strings.ToLower(filepath.Ext(path))
	var duration time.Duration
	switch ext {
	case ".mp3":
		duration = mp3Duration(path)
	case ".flac":
		duration = flacDuration(path)
	case ".wav":
		duration = wavDuration(path)
	case ".aif", ".aiff":
		duration = aiffDuration(path)
	case ".m4a":
		duration = mp4Duration(path)
	case ".aac":
		duration = aacDuration(path)
	case ".ogg", ".opus":
		duration = oggDuration(path)
	}
	if duration <= 0 {
		return 0
	}
	return math.Round(duration.Seconds()*1000) / 1000
}

func mp3Duration(path string) time.Duration {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	header := make([]byte, 10)
	if _, readErr := io.ReadFull(file, header); readErr == nil && string(header[:3]) == "ID3" {
		size := int64(header[6]&0x7f)<<21 | int64(header[7]&0x7f)<<14 | int64(header[8]&0x7f)<<7 | int64(header[9]&0x7f)
		if header[5]&0x10 != 0 {
			size += 10
		}
		_, _ = file.Seek(size, io.SeekCurrent)
	} else {
		_, _ = file.Seek(0, io.SeekStart)
	}
	decoder := mp3.NewDecoder(file)
	var frame mp3.Frame
	var duration time.Duration
	for {
		var skipped int
		if err := decoder.Decode(&frame, &skipped); err != nil {
			break
		}
		duration += frame.Duration()
	}
	return duration
}

func flacDuration(path string) time.Duration {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	buffer := make([]byte, 42)
	if _, err = io.ReadFull(file, buffer); err != nil || string(buffer[:4]) != "fLaC" || buffer[4]&0x7f != 0 {
		return 0
	}
	blockSize := uint32(buffer[5])<<16 | uint32(buffer[6])<<8 | uint32(buffer[7])
	if blockSize < 34 {
		return 0
	}
	rate := uint64(buffer[18])<<12 | uint64(buffer[19])<<4 | uint64(buffer[20]>>4)
	total := uint64(buffer[21]&0x0f)<<32 | uint64(binary.BigEndian.Uint32(buffer[22:26]))
	if rate == 0 {
		return 0
	}
	return time.Duration(float64(total) / float64(rate) * float64(time.Second))
}

func wavDuration(path string) time.Duration {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return 0
	}
	header := make([]byte, 12)
	if _, err = io.ReadFull(file, header); err != nil || string(header[:4]) != "RIFF" || string(header[8:]) != "WAVE" {
		return 0
	}
	var bytesPerSecond, dataSize uint32
	for {
		chunk := make([]byte, 8)
		if _, err = io.ReadFull(file, chunk); err != nil {
			break
		}
		size := binary.LittleEndian.Uint32(chunk[4:])
		position, seekErr := file.Seek(0, io.SeekCurrent)
		paddedSize := int64(size) + int64(size&1)
		if seekErr != nil || paddedSize < int64(size) || position+paddedSize > info.Size() {
			return 0
		}
		if string(chunk[:4]) == "fmt " && size >= 8 {
			format := make([]byte, 8)
			if _, err = io.ReadFull(file, format); err != nil {
				break
			}
			bytesPerSecond = binary.LittleEndian.Uint32(format[4:8])
			if _, err = file.Seek(paddedSize-8, io.SeekCurrent); err != nil {
				break
			}
		} else if string(chunk[:4]) == "data" {
			dataSize = size
			break
		} else if _, err = file.Seek(paddedSize, io.SeekCurrent); err != nil {
			break
		}
	}
	if bytesPerSecond == 0 {
		return 0
	}
	return time.Duration(float64(dataSize) / float64(bytesPerSecond) * float64(time.Second))
}

func aiffDuration(path string) time.Duration {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	header := make([]byte, 12)
	if _, err = io.ReadFull(file, header); err != nil || string(header[:4]) != "FORM" || (string(header[8:]) != "AIFF" && string(header[8:]) != "AIFC") {
		return 0
	}
	for {
		chunk := make([]byte, 8)
		if _, err = io.ReadFull(file, chunk); err != nil {
			return 0
		}
		size := binary.BigEndian.Uint32(chunk[4:])
		if string(chunk[:4]) == "COMM" && size >= 18 {
			comm := make([]byte, 18)
			if _, err = io.ReadFull(file, comm); err != nil {
				return 0
			}
			frames := binary.BigEndian.Uint32(comm[2:6])
			rate := extended80(comm[8:18])
			if rate > 0 {
				return time.Duration(float64(frames) / rate * float64(time.Second))
			}
			return 0
		}
		if _, err = file.Seek(int64(size+(size&1)), io.SeekCurrent); err != nil {
			return 0
		}
	}
}

func extended80(value []byte) float64 {
	if len(value) != 10 {
		return 0
	}
	exponent := int(binary.BigEndian.Uint16(value[:2]) & 0x7fff)
	mantissa := binary.BigEndian.Uint64(value[2:])
	if exponent == 0 || mantissa == 0 {
		return 0
	}
	result := math.Ldexp(float64(mantissa), exponent-16383-63)
	if value[0]&0x80 != 0 {
		return -result
	}
	return result
}

func mp4Duration(path string) time.Duration {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return 0
	}
	return findMP4Duration(file, 0, info.Size(), 0)
}

func findMP4Duration(file *os.File, start, length int64, depth int) time.Duration {
	if depth > 5 {
		return 0
	}
	position, end := start, start+length
	for position+8 <= end {
		header := make([]byte, 16)
		if _, err := file.ReadAt(header[:8], position); err != nil {
			return 0
		}
		size := int64(binary.BigEndian.Uint32(header[:4]))
		headerSize := int64(8)
		if size == 1 {
			if _, err := file.ReadAt(header[8:16], position+8); err != nil {
				return 0
			}
			size, headerSize = int64(binary.BigEndian.Uint64(header[8:16])), 16
		} else if size == 0 {
			size = end - position
		}
		if size < headerSize || position+size > end {
			return 0
		}
		kind := string(header[4:8])
		if kind == "mvhd" {
			body := make([]byte, 32)
			if _, err := file.ReadAt(body, position+headerSize); err != nil {
				return 0
			}
			var scale uint32
			var ticks uint64
			if body[0] == 1 {
				scale = binary.BigEndian.Uint32(body[20:24])
				ticks = binary.BigEndian.Uint64(body[24:32])
			} else {
				scale = binary.BigEndian.Uint32(body[12:16])
				ticks = uint64(binary.BigEndian.Uint32(body[16:20]))
			}
			if scale > 0 {
				return time.Duration(float64(ticks) / float64(scale) * float64(time.Second))
			}
		}
		if kind == "moov" || kind == "trak" || kind == "mdia" {
			if duration := findMP4Duration(file, position+headerSize, size-headerSize, depth+1); duration > 0 {
				return duration
			}
		}
		position += size
	}
	return 0
}

func aacDuration(path string) time.Duration {
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	rates := [...]int{96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350}
	var samples int64
	var sampleRate int
	for {
		header := make([]byte, 7)
		if _, err = io.ReadFull(file, header); err != nil {
			break
		}
		if header[0] != 0xff || header[1]&0xf6 != 0xf0 {
			if _, err = file.Seek(-6, io.SeekCurrent); err != nil {
				break
			}
			continue
		}
		index := int((header[2] >> 2) & 0xf)
		if index >= len(rates) {
			break
		}
		sampleRate = rates[index]
		frameLength := int64(header[3]&3)<<11 | int64(header[4])<<3 | int64(header[5]>>5)
		if frameLength < 7 {
			break
		}
		samples += int64((header[6]&3)+1) * 1024
		if _, err = file.Seek(frameLength-7, io.SeekCurrent); err != nil {
			break
		}
	}
	if sampleRate == 0 {
		return 0
	}
	return time.Duration(float64(samples) / float64(sampleRate) * float64(time.Second))
}

func oggCodec(path string) string {
	prefix := oggPrefix(path)
	if bytes.Contains(prefix, []byte("OpusHead")) {
		return "opus"
	}
	if bytes.Contains(prefix, []byte("\x01vorbis")) {
		return "vorbis"
	}
	return "ogg"
}

func oggPrefix(path string) []byte {
	probe, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer probe.Close()
	prefix := make([]byte, 64<<10)
	count, _ := probe.Read(prefix)
	return prefix[:count]
}

func oggDuration(path string) time.Duration {
	prefix := oggPrefix(path)
	rate := uint32(0)
	if index := bytes.Index(prefix, []byte("OpusHead")); index >= 0 {
		rate = 48000
	} else if index := bytes.Index(prefix, []byte("\x01vorbis")); index >= 0 && index+16 <= len(prefix) {
		rate = binary.LittleEndian.Uint32(prefix[index+12 : index+16])
	}
	if rate == 0 {
		return 0
	}
	file, err := os.Open(path)
	if err != nil {
		return 0
	}
	defer file.Close()
	var last uint64
	for {
		header := make([]byte, 27)
		if _, err = io.ReadFull(file, header); err != nil {
			break
		}
		if string(header[:4]) != "OggS" {
			break
		}
		granule := binary.LittleEndian.Uint64(header[6:14])
		segments := make([]byte, int(header[26]))
		if _, err = io.ReadFull(file, segments); err != nil {
			break
		}
		payload := int64(0)
		for _, size := range segments {
			payload += int64(size)
		}
		if _, err = file.Seek(payload, io.SeekCurrent); err != nil {
			break
		}
		if granule != math.MaxUint64 {
			last = granule
		}
	}
	return time.Duration(float64(last) / float64(rate) * float64(time.Second))
}
