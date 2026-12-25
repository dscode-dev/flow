// Package guestweb serves the page a guest opens from an invitation link. It is
// static: the credential lives in the URL fragment, which browsers never send,
// and the page talks to the same public API as any other client.
package guestweb

import (
	"bytes"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"html"
	"net/http"

	"github.com/go-chi/chi/v5"
)

//go:embed static
var files embed.FS

const (
	Path = "/convite"
	// Everything comes from this origin: no fonts, scripts or images from others.
	policy = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
)

type asset struct {
	body              []byte
	contentType, etag string
}

// Handler receives the public origin (empty when not configured). Link previews
// need an absolute image address and never contain anything about the event.
type Handler struct{ assets map[string]asset }

func New(origin string) *Handler {
	h := &Handler{assets: map[string]asset{}}
	for route, f := range map[string][2]string{
		"":             {"index.html", "text/html; charset=utf-8"},
		"/app.js":      {"app.js", "text/javascript; charset=utf-8"},
		"/style.css":   {"style.css", "text/css; charset=utf-8"},
		"/icon.svg":    {"icon.svg", "image/svg+xml"},
		"/preview.png": {"preview.png", "image/png"},
	} {
		body, err := files.ReadFile("static/" + f[0])
		if err != nil {
			panic(err) // Embedded at build time; a missing file never compiles into a release.
		}
		if route == "" {
			preview := ""
			if origin != "" {
				preview = `<meta property="og:image" content="` + html.EscapeString(origin+Path+"/preview.png") + `">` + "\n" +
					`<meta property="og:image:width" content="1200">` + "\n" + `<meta property="og:image:height" content="630">` + "\n"
			}
			body = bytes.Replace(body, []byte("{{preview}}"), []byte(preview), 1)
		}
		sum := sha256.Sum256(body)
		h.assets[route] = asset{body, f[1], `"` + hex.EncodeToString(sum[:12]) + `"`}
	}
	return h
}

func (h *Handler) Register(r chi.Router) {
	for route, a := range h.assets {
		serve := func(w http.ResponseWriter, r *http.Request) {
			head := w.Header()
			head.Set("Content-Security-Policy", policy)
			head.Set("Referrer-Policy", "no-referrer")
			head.Set("X-Robots-Tag", "noindex, nofollow")
			head.Set("Permissions-Policy", "camera=(), geolocation=(), microphone=()")
			// Always revalidated: a deploy never leaves page and script out of step.
			head.Set("Cache-Control", "no-cache")
			head.Set("ETag", a.etag)
			head.Set("Content-Type", a.contentType)
			if r.Header.Get("If-None-Match") == a.etag {
				w.WriteHeader(http.StatusNotModified)
				return
			}
			if r.Method != http.MethodHead {
				_, _ = w.Write(a.body)
			}
		}
		r.Get(Path+route, serve)
		r.Head(Path+route, serve)
	}
}
