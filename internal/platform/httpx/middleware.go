// Package httpx is the HTTP plumbing every service shares: middleware, JSON
// helpers, and one consistent way to turn errors into responses
package httpx

import (
	"log/slog"
	"net/http"
	"slices"
	"time"
)

// Middleware wraps a handler to add behavior around every request
type Middleware func(http.Handler) http.Handler

// Chain wraps h in mw. The first middleware is the outermost, it sees the request
// first and the response last
func Chain(h http.Handler, mw ...Middleware) http.Handler {
	for _, m := range slices.Backward(mw) {
		h = m(h)
	}

	return h
}

// statusRecorder is a ResponseWriter that remembers the status code and counts
// the bytes written, which the standard ResponseWriter doesn't expose
type statusRecorder struct {
	http.ResponseWriter
	status       int
	bytesWritten int
}

func (w *statusRecorder) WriteHeader(status int) {
	if w.status == 0 {
		w.status = status
	}
	w.ResponseWriter.WriteHeader(status)
}

func (w *statusRecorder) Write(b []byte) (int, error) {
	if w.status == 0 {
		w.status = http.StatusOK
	}
	n, err := w.ResponseWriter.Write(b)
	w.bytesWritten += n
	return n, err
}

// Unwrap lets http.ReponseController reach the real ResponseWriter, for
// features like Flush that our wrapper doesn't implement itself
func (w *statusRecorder) Unwrap() http.ResponseWriter {
	return w.ResponseWriter
}

// AccessLog logs one line per request when it completes: the method, path,
// status, duration and response size. Server errors are logged as errors
func AccessLog(logger *slog.Logger) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if quiet(r) {
				next.ServeHTTP(w, r)
				return
			}
			start := time.Now()
			rec := &statusRecorder{ResponseWriter: w}
			next.ServeHTTP(rec, r)

			if rec.status == 0 {
				rec.status = http.StatusOK
			}

			level := slog.LevelInfo
			if rec.status >= 500 {
				level = slog.LevelError
			}
			logger.LogAttrs(r.Context(), level, "request",
				slog.String("method", r.Method),
				slog.String("path", r.URL.Path),
				slog.Int("status", rec.status),
				slog.Int("bytes", rec.bytesWritten),
				slog.Duration("duration", time.Since(start)),
			)
		})
	}
}
