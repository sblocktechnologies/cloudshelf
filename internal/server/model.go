package server

import (
	"encoding/json"
	"os"
)

type ItemFile struct {
	ID           string `json:"id"`
	Role         string `json:"role"`
	Order        int    `json:"order"`
	RelativePath string `json:"relativePath"`
	Name         string `json:"name"`
	MediaType    string `json:"mediaType"`
	Size         int64  `json:"size"`
	MTime        int64  `json:"mtime"`
	SHA256       string `json:"sha256"`
	ETag         string `json:"etag"`
	ContentURL   string `json:"contentUrl"`
	Path         string `json:"-"`
}

type LaunchMetadata struct {
	Type          string `json:"type"`
	ContentFileID string `json:"contentFileId"`
	SuggestedCore string `json:"suggestedCore,omitempty"`
}

type GameMetadata struct {
	PlatformID   string         `json:"platformId"`
	PlatformName string         `json:"platformName"`
	Language     string         `json:"language,omitempty"`
	Launch       LaunchMetadata `json:"launch"`
}

type ComicMetadata struct {
	Series           string   `json:"series,omitempty"`
	Number           float64  `json:"number,omitempty"`
	Volume           int      `json:"volume,omitempty"`
	Publisher        string   `json:"publisher,omitempty"`
	Year             int      `json:"year,omitempty"`
	PageCount        int      `json:"pageCount,omitempty"`
	ReadingDirection string   `json:"readingDirection,omitempty"`
	Language         string   `json:"language,omitempty"`
	Genres           []string `json:"genres,omitempty"`
}

type BookMetadata struct {
	Author    string   `json:"author,omitempty"`
	Series    string   `json:"series,omitempty"`
	Number    float64  `json:"number,omitempty"`
	Publisher string   `json:"publisher,omitempty"`
	Published string   `json:"published,omitempty"`
	Language  string   `json:"language,omitempty"`
	ISBN      string   `json:"isbn,omitempty"`
	Genres    []string `json:"genres,omitempty"`
	// PageCount is exact for PDFs and a print-length estimate for EPUBs.
	PageCount int `json:"pageCount,omitempty"`
}

type MusicMetadata struct {
	Artist          string   `json:"artist"`
	ArtistSort      string   `json:"artistSort,omitempty"`
	ArtistID        string   `json:"artistId"`
	Album           string   `json:"album"`
	AlbumSort       string   `json:"albumSort,omitempty"`
	AlbumID         string   `json:"albumId"`
	AlbumArtist     string   `json:"albumArtist,omitempty"`
	TrackNumber     int      `json:"trackNumber,omitempty"`
	TrackTotal      int      `json:"trackTotal,omitempty"`
	DiscNumber      int      `json:"discNumber,omitempty"`
	DiscTotal       int      `json:"discTotal,omitempty"`
	Year            int      `json:"year,omitempty"`
	Date            string   `json:"date,omitempty"`
	Genres          []string `json:"genres,omitempty"`
	DurationSeconds float64  `json:"durationSeconds,omitempty"`
	Codec           string   `json:"codec,omitempty"`
	// Loudness is published when ffmpeg measured the track; see music_loudness.go.
	Loudness *MusicLoudness `json:"loudness,omitempty"`
	// Lyrics names the kind and source of lyrics served by the lyrics route; see music_lyrics.go.
	Lyrics *MusicLyricsSummary `json:"lyrics,omitempty"`
}

type VideoStreamMetadata struct {
	Index              int    `json:"index"`
	Codec              string `json:"codec"`
	Profile            string `json:"profile,omitempty"`
	PixelFormat        string `json:"pixelFormat,omitempty"`
	Level              int    `json:"level,omitempty"`
	Width              int    `json:"width,omitempty"`
	Height             int    `json:"height,omitempty"`
	DisplayAspectRatio string `json:"displayAspectRatio,omitempty"`
	Default            bool   `json:"default,omitempty"`
	AttachedPicture    bool   `json:"attachedPicture,omitempty"`
}

type AudioStreamMetadata struct {
	RawLanguage   *string        `json:"rawLanguage,omitempty"`
	LanguageKnown bool           `json:"languageKnown"`
	StreamID      string         `json:"streamId,omitempty"`
	ChannelLayout string         `json:"channelLayout,omitempty"`
	Profile       string         `json:"profile,omitempty"`
	SampleRate    string         `json:"sampleRate,omitempty"`
	Dispositions  map[string]int `json:"dispositions,omitempty"`
	Forced        bool           `json:"forced,omitempty"`
	Index         int            `json:"index"`
	Codec         string         `json:"codec"`
	Language      string         `json:"language,omitempty"`
	Title         string         `json:"title,omitempty"`
	Channels      int            `json:"channels,omitempty"`
	Default       bool           `json:"default,omitempty"`
}

type SubtitleStreamMetadata struct {
	PairedFileID  string         `json:"pairedFileId,omitempty"`
	RawLanguage   *string        `json:"rawLanguage,omitempty"`
	LanguageKnown bool           `json:"languageKnown"`
	StreamID      string         `json:"streamId,omitempty"`
	Dispositions  map[string]int `json:"dispositions,omitempty"`
	FileSHA256    string         `json:"fileSha256,omitempty"`
	LanguageHint  string         `json:"languageHint,omitempty"`
	HintBasis     string         `json:"hintBasis,omitempty"`
	Index         int            `json:"index"`
	Codec         string         `json:"codec"`
	Language      string         `json:"language,omitempty"`
	Title         string         `json:"title,omitempty"`
	Default       bool           `json:"default,omitempty"`
	Forced        bool           `json:"forced,omitempty"`
	External      bool           `json:"external,omitempty"`
	FileID        string         `json:"fileId,omitempty"`
}

type AnimeMetadata struct {
	Kind            string                   `json:"kind"`
	Series          string                   `json:"series"`
	SeriesID        string                   `json:"seriesId"`
	Season          int                      `json:"season,omitempty"`
	SeasonID        string                   `json:"seasonId,omitempty"`
	Episode         int                      `json:"episode,omitempty"`
	EpisodeEnd      int                      `json:"episodeEnd,omitempty"`
	EpisodeTitle    string                   `json:"episodeTitle,omitempty"`
	Year            int                      `json:"year,omitempty"`
	Provider        string                   `json:"provider,omitempty"`
	ProviderID      string                   `json:"providerId,omitempty"`
	DurationSeconds float64                  `json:"durationSeconds,omitempty"`
	Container       string                   `json:"container,omitempty"`
	VideoStreams    []VideoStreamMetadata    `json:"videoStreams"`
	AudioStreams    []AudioStreamMetadata    `json:"audioStreams"`
	SubtitleStreams []SubtitleStreamMetadata `json:"subtitleStreams"`
}

type NotebookMetadata struct {
	Description   string  `json:"description,omitempty"`
	CoverColor    string  `json:"coverColor"`
	CoverStyle    string  `json:"coverStyle"`
	BindingStyle  string  `json:"bindingStyle"`
	PageWidthMM   float64 `json:"pageWidthMm"`
	PageHeightMM  float64 `json:"pageHeightMm"`
	PaperStyle    string  `json:"paperStyle"`
	LineSpacingMM float64 `json:"lineSpacingMm"`
	PageCount     int     `json:"pageCount"`
	Revision      int     `json:"revision"`
	UpdatedAt     string  `json:"updatedAt"`
}

type MediaMetadata struct {
	Game     *GameMetadata     `json:"game,omitempty"`
	Comic    *ComicMetadata    `json:"comic,omitempty"`
	Book     *BookMetadata     `json:"book,omitempty"`
	Music    *MusicMetadata    `json:"music,omitempty"`
	Anime    *AnimeMetadata    `json:"anime,omitempty"`
	Notebook *NotebookMetadata `json:"notebook,omitempty"`
}

type PackagePanel struct {
	Left   float64 `json:"left"`
	Top    float64 `json:"top"`
	Right  float64 `json:"right"`
	Bottom float64 `json:"bottom"`
}

type PackageRecord struct {
	EditionIdentity string       `json:"editionIdentity,omitempty"`
	Format          string       `json:"format"`
	WidthMM         float64      `json:"widthMm"`
	HeightMM        float64      `json:"heightMm"`
	DepthMM         float64      `json:"depthMm"`
	Material        string       `json:"material"`
	Provenance      string       `json:"provenance,omitempty"`
	Source          string       `json:"source,omitempty"`
	Region          string       `json:"region,omitempty"`
	Front           PackagePanel `json:"front,omitempty"`
	Spine           PackagePanel `json:"spine,omitempty"`
	Back            PackagePanel `json:"back,omitempty"`
	Version         int          `json:"version,omitempty"`
}

type Item struct {
	ID          string              `json:"id"`
	LibraryID   string              `json:"libraryId"`
	Type        string              `json:"type"`
	Title       string              `json:"title"`
	SortTitle   string              `json:"sortTitle"`
	Summary     string              `json:"summary,omitempty"`
	Description string              `json:"description,omitempty"`
	Series      string              `json:"series,omitempty"`
	Number      float64             `json:"number,omitempty"`
	Assets      map[string][]string `json:"assets"`
	Files       []ItemFile          `json:"files"`
	Media       MediaMetadata       `json:"media"`
	Package     *PackageRecord      `json:"package,omitempty"`
	// AddedAt is when the item first entered the catalog (RFC 3339, UTC).
	AddedAt string `json:"addedAt,omitempty"`

	// These fields are compatibility aliases for the primary file. New clients
	// should use files[]. They can be removed in a future API version.
	Platform     string `json:"platform,omitempty"`
	RelativePath string `json:"relativePath"`
	MediaType    string `json:"mediaType"`
	Size         int64  `json:"size"`
	MTime        int64  `json:"mtime"`
	SHA256       string `json:"sha256"`
	ETag         string `json:"etag"`
	FileURL      string `json:"fileUrl"`
	Path         string `json:"-"`
}

type sidecar struct {
	Title            string   `json:"title"`
	SortTitle        string   `json:"sortTitle"`
	Summary          string   `json:"summary"`
	Description      string   `json:"description"`
	Series           string   `json:"series"`
	Number           float64  `json:"number"`
	Author           string   `json:"author"`
	Publisher        string   `json:"publisher"`
	Published        string   `json:"published"`
	Language         string   `json:"language"`
	ISBN             string   `json:"isbn"`
	Genres           []string `json:"genres"`
	Artist           string   `json:"artist"`
	ArtistSort       string   `json:"artistSort"`
	Album            string   `json:"album"`
	AlbumSort        string   `json:"albumSort"`
	AlbumArtist      string   `json:"albumArtist"`
	Date             string   `json:"date"`
	TrackNumber      int      `json:"trackNumber"`
	TrackTotal       int      `json:"trackTotal"`
	DiscNumber       int      `json:"discNumber"`
	DiscTotal        int      `json:"discTotal"`
	Volume           int      `json:"volume"`
	Year             int      `json:"year"`
	ReadingDirection string   `json:"readingDirection"`
	Kind             string   `json:"kind"`
	Season           int      `json:"season"`
	Episode          int      `json:"episode"`
	EpisodeEnd       int      `json:"episodeEnd"`
	EpisodeTitle     string   `json:"episodeTitle"`
	Provider         string   `json:"provider"`
	ProviderID       string   `json:"providerId"`
}

type envelope struct {
	APIVersion string `json:"apiVersion"`
	Data       any    `json:"data"`
}

type libraryDTO struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Type string `json:"type"`
}

type catalogResponse struct {
	Library  libraryDTO `json:"library"`
	Revision string     `json:"revision"`
	Items    []Item     `json:"items"`
}

func decodeSidecar(path string) sidecar {
	data, err := os.ReadFile(path)
	if err != nil {
		return sidecar{}
	}
	var value sidecar
	if json.Unmarshal(data, &value) != nil {
		return sidecar{}
	}
	return value
}
