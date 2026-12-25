package guestweb

import (
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
)

func get(h http.Handler, method, path, etag string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, nil)
	if etag != "" {
		r.Header.Set("If-None-Match", etag)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}
func TestPage(t *testing.T) {
	router := chi.NewRouter()
	New("https://convite.example").Register(router)
	page := get(router, "GET", Path, "")
	body := page.Body.String()
	if page.Code != 200 || !strings.Contains(body, `content="https://convite.example/convite/preview.png"`) || strings.Contains(body, "{{") {
		t.Fatal("page", page.Code)
	}
	for _, part := range []string{"script-src 'self'", "connect-src 'self'", "frame-ancestors 'none'"} {
		if !strings.Contains(page.Header().Get("Content-Security-Policy"), part) {
			t.Fatal("policy", part)
		}
	}
	if page.Header().Get("Referrer-Policy") != "no-referrer" || !strings.Contains(page.Header().Get("X-Robots-Tag"), "noindex") {
		t.Fatal("privacy headers")
	}
	// Inline code would be refused by the policy: every asset must be a file here.
	if regexp.MustCompile(`(?i)<style|\sstyle=|\son[a-z]+=|<script>`).MatchString(body) {
		t.Fatal("inline code")
	}
	for _, ref := range regexp.MustCompile(`(?:src|href)="([^"]+)"`).FindAllStringSubmatch(body, -1) {
		if got := get(router, "GET", ref[1], ""); got.Code != 200 || got.Body.Len() == 0 {
			t.Fatal("asset", ref[1], got.Code)
		}
	}
	if w := get(router, "GET", Path, page.Header().Get("ETag")); w.Code != 304 || w.Body.Len() != 0 {
		t.Fatal("revalidation", w.Code)
	}
	if w := get(router, "HEAD", Path, ""); w.Code != 200 || w.Body.Len() != 0 {
		t.Fatal("head", w.Code)
	}
	plain := chi.NewRouter()
	New("").Register(plain)
	if strings.Contains(get(plain, "GET", Path, "").Body.String(), "og:image") {
		t.Fatal("preview without public origin")
	}
}
