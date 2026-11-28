package server

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeTextLayer(t *testing.T, app *App, item Item, mutate func(map[string]any)) {
	t.Helper()
	token := map[string]any{"surface": "大会", "reading": "たいかい", "base": "大会", "pos": "名詞", "unknown": false,
		"ruby":  []map[string]any{{"text": "大会", "rt": "たいかい"}},
		"gloss": map[string]any{"headword": "大会", "reading": "たいかい", "glosses": []string{"tournament; convention"}}}
	page := func(index int, boxes ...map[string]any) map[string]any {
		if boxes == nil {
			boxes = []map[string]any{}
		}
		return map[string]any{"index": index, "width": 532, "height": 744, "boxes": boxes}
	}
	layer := map[string]any{
		"version": 1, "documentSha256": strings.ToUpper(item.SHA256), "pageCount": 3,
		"pages": []map[string]any{
			page(0),
			page(1, map[string]any{"id": "p1-a", "bbox": []int{447, 56, 486, 164}, "vertical": true, "text": "大会", "tokens": []map[string]any{token}}),
			page(2),
		},
	}
	if mutate != nil {
		mutate(layer)
	}
	data, err := json.Marshal(layer)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(app.textLayerRoot(), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(app.textLayerRoot(), strings.ToLower(item.SHA256)+".json"), data, 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestComicTextLayerIsServedWithETagAndConditionalRequests(t *testing.T) {
	app, game, comic := testApp(t)
	headers := map[string]string{"Authorization": "Bearer secret"}
	missing := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/text-layer", headers)
	if missing.Code != http.StatusNotFound {
		t.Fatalf("missing layer status=%d", missing.Code)
	}
	writeTextLayer(t, app, comic, nil)
	response := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/text-layer", headers)
	if response.Code != http.StatusOK || response.Header().Get("ETag") == "" ||
		!strings.Contains(response.Body.String(), `"rt":"たいかい"`) || !strings.Contains(response.Body.String(), `"cloudshelf/v1"`) {
		t.Fatalf("status=%d etag=%q body=%s", response.Code, response.Header().Get("ETag"), response.Body.String())
	}
	conditional := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/text-layer", map[string]string{
		"Authorization": "Bearer secret", "If-None-Match": response.Header().Get("ETag"),
	})
	if conditional.Code != http.StatusNotModified {
		t.Fatalf("conditional status=%d", conditional.Code)
	}
	if anonymous := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/text-layer", nil); anonymous.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous status=%d", anonymous.Code)
	}
	if other := request(t, app, http.MethodGet, "/api/v1/items/"+game.ID+"/text-layer", headers); other.Code != http.StatusNotFound {
		t.Fatalf("non-comic status=%d", other.Code)
	}
	if put := request(t, app, http.MethodPut, "/api/v1/items/"+comic.ID+"/text-layer", headers); put.Code != http.StatusMethodNotAllowed {
		t.Fatalf("put status=%d", put.Code)
	}
}

func TestComicTextLayerRejectsMismatchedOrMalformedLayers(t *testing.T) {
	cases := map[string]func(map[string]any){
		"other document": func(l map[string]any) { l["documentSha256"] = strings.Repeat("0", 64) },
		"wrong version":  func(l map[string]any) { l["version"] = 2 },
		"page count":     func(l map[string]any) { l["pageCount"] = 2 },
		"box outside page": func(l map[string]any) {
			l["pages"].([]map[string]any)[1]["boxes"].([]map[string]any)[0]["bbox"] = []int{0, 0, 600, 10}
		},
		"empty tokens": func(l map[string]any) {
			l["pages"].([]map[string]any)[1]["boxes"].([]map[string]any)[0]["tokens"] = []any{}
		},
		"page index gap": func(l map[string]any) { l["pages"].([]map[string]any)[2]["index"] = 5 },
	}
	for name, mutate := range cases {
		t.Run(name, func(t *testing.T) {
			app, _, comic := testApp(t)
			writeTextLayer(t, app, comic, mutate)
			response := request(t, app, http.MethodGet, "/api/v1/items/"+comic.ID+"/text-layer", map[string]string{"Authorization": "Bearer secret"})
			if response.Code != http.StatusNotFound {
				t.Fatalf("%s: status=%d body=%s", name, response.Code, response.Body.String())
			}
		})
	}
}
