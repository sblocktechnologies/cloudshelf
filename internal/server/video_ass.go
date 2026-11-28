package server

import (
	"bufio"
	"bytes"
	"fmt"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// assTypesetTag matches override tags that position, animate, draw, or karaoke-time text.
// Fansub ASS tracks use them for signs and per-syllable effects, which turn into
// unreadable floods of cues when flattened to WebVTT, so those events are dropped.
var assTypesetTag = regexp.MustCompile(`\\(pos|move|org|i?clip|t)\(|\\p[1-9]|\\[kK][fo]?[0-9]`)

var assOverrideBlock = regexp.MustCompile(`\{[^}]*\}`)
var assTopAlign = regexp.MustCompile(`\\an?([0-9]+)`)

type assCue struct {
	start, end int // milliseconds
	text       string
	top        bool
}

// assToVTT converts ASS/SSA dialogue to plain WebVTT. It keeps dialogue, italics, line
// breaks, and top placement, merges duplicated layers, and drops typesetting and
// karaoke events. It returns the WebVTT body and the number of cues kept.
func assToVTT(data []byte) ([]byte, int) {
	section := ""
	styleFormat, eventFormat := []string{}, []string{}
	topStyles := map[string]bool{}
	cues := []assCue{}
	seen := map[string]bool{}
	scanner := bufio.NewScanner(bytes.NewReader(bytes.TrimPrefix(data, []byte("\xef\xbb\xbf"))))
	scanner.Buffer(make([]byte, 64<<10), 4<<20)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			section = strings.ToLower(line)
			continue
		}
		key, value, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		value = strings.TrimSpace(value)
		switch {
		case key == "Format" && strings.Contains(section, "styles"):
			styleFormat = splitASSFields(value, 0)
		case key == "Style" && len(styleFormat) > 0:
			fields := splitASSFields(value, len(styleFormat))
			name, align := assField(styleFormat, fields, "Name"), assField(styleFormat, fields, "Alignment")
			if n, err := strconv.Atoi(align); err == nil && assAlignmentIsTop(n, strings.HasPrefix(section, "[v4 styles")) {
				topStyles[name] = true
			}
		case key == "Format" && section == "[events]":
			eventFormat = splitASSFields(value, 0)
		case key == "Dialogue" && len(eventFormat) > 0:
			fields := splitASSFields(value, len(eventFormat))
			raw := assField(eventFormat, fields, "Text")
			if raw == "" || assTypesetTag.MatchString(raw) {
				continue
			}
			start, okStart := parseASSTime(assField(eventFormat, fields, "Start"))
			end, okEnd := parseASSTime(assField(eventFormat, fields, "End"))
			if !okStart || !okEnd || end <= start {
				continue
			}
			text := assPlainText(raw)
			if strings.TrimSpace(text) == "" {
				continue
			}
			top := topStyles[assField(eventFormat, fields, "Style")]
			for _, block := range assOverrideBlock.FindAllString(raw, -1) {
				if m := assTopAlign.FindStringSubmatch(block); m != nil {
					n, _ := strconv.Atoi(m[1])
					top = assAlignmentIsTop(n, strings.Contains(block, `\a`) && !strings.Contains(block, `\an`))
				}
			}
			id := fmt.Sprintf("%d|%d|%s", start, end, text)
			if seen[id] {
				continue
			}
			seen[id] = true
			cues = append(cues, assCue{start, end, text, top})
		}
	}
	sort.SliceStable(cues, func(i, j int) bool { return cues[i].start < cues[j].start })
	// Glow and shadow layers repeat a line with timing a frame apart; show it once.
	merged := cues[:0]
	for _, cue := range cues {
		duplicate := false
		for k := len(merged) - 1; k >= 0 && cue.start-merged[k].start <= 200; k-- {
			if merged[k].text == cue.text {
				duplicate = true
				break
			}
		}
		if !duplicate {
			merged = append(merged, cue)
		}
	}
	cues = merged
	var out bytes.Buffer
	out.WriteString("WEBVTT\n")
	for _, cue := range cues {
		out.WriteString("\n" + vttTime(cue.start) + " --> " + vttTime(cue.end))
		if cue.top {
			out.WriteString(" line:5%")
		}
		out.WriteString("\n" + cue.text + "\n")
	}
	return out.Bytes(), len(cues)
}

// assAlignmentIsTop reads numpad alignment (7-9 top), or legacy SSA alignment (5-7 and 9-11 top).
func assAlignmentIsTop(n int, legacy bool) bool {
	if legacy {
		return n >= 5 && n <= 7 || n >= 9 && n <= 11
	}
	return n >= 7 && n <= 9
}

// splitASSFields splits a comma list into at most count fields; the last keeps its commas.
func splitASSFields(value string, count int) []string {
	if count <= 0 {
		parts := strings.Split(value, ",")
		for i := range parts {
			parts[i] = strings.TrimSpace(parts[i])
		}
		return parts
	}
	return strings.SplitN(value, ",", count)
}

func assField(format, fields []string, name string) string {
	for i, f := range format {
		if strings.EqualFold(f, name) && i < len(fields) {
			if name == "Text" {
				return fields[i]
			}
			return strings.TrimSpace(fields[i])
		}
	}
	return ""
}

// assPlainText strips override blocks, keeping italics as <i>, and escapes WebVTT markup.
func assPlainText(raw string) string {
	var b strings.Builder
	italic := false
	last := 0
	for _, loc := range assOverrideBlock.FindAllStringIndex(raw, -1) {
		b.WriteString(escapeVTT(raw[last:loc[0]]))
		block := raw[loc[0]:loc[1]]
		if strings.Contains(block, `\i1`) && !italic {
			b.WriteString("<i>")
			italic = true
		} else if strings.Contains(block, `\i0`) && italic {
			b.WriteString("</i>")
			italic = false
		}
		last = loc[1]
	}
	b.WriteString(escapeVTT(raw[last:]))
	if italic {
		b.WriteString("</i>")
	}
	text := strings.NewReplacer(`\N`, "\n", `\n`, "\n", `\h`, " ").Replace(b.String())
	lines := strings.Split(text, "\n")
	kept := lines[:0]
	for _, line := range lines {
		if line = strings.TrimSpace(line); line != "" && line != "<i></i>" {
			kept = append(kept, line)
		}
	}
	return strings.Join(kept, "\n")
}

func escapeVTT(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", "-->", "->").Replace(s)
}

// parseASSTime reads h:mm:ss.cc.
func parseASSTime(value string) (int, bool) {
	h, rest, ok := strings.Cut(value, ":")
	if !ok {
		return 0, false
	}
	m, rest, ok := strings.Cut(rest, ":")
	if !ok {
		return 0, false
	}
	seconds, err := strconv.ParseFloat(rest, 64)
	hours, err1 := strconv.Atoi(h)
	minutes, err2 := strconv.Atoi(m)
	if err != nil || err1 != nil || err2 != nil || hours < 0 || minutes < 0 || seconds < 0 {
		return 0, false
	}
	return (hours*3600+minutes*60)*1000 + int(seconds*1000+0.5), true
}

func vttTime(ms int) string {
	return fmt.Sprintf("%02d:%02d:%02d.%03d", ms/3600000, ms/60000%60, ms/1000%60, ms%1000)
}
