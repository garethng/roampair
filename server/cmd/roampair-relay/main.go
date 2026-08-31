package main

import (
	"log/slog"
	"net/http"
	"os"
	"time"

	"github.com/zjz-connect/roampair/server/internal/relay"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	token := os.Getenv("ROAMPAIR_TOKEN")
	if token == "" {
		logger.Error("ROAMPAIR_TOKEN is required")
		os.Exit(1)
	}
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}

	hub := relay.New(token, logger)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", hub.Health)
	mux.HandleFunc("GET /v1/relay", hub.Relay)
	server := &http.Server{Addr: ":" + port, Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	logger.Info("relay listening", "port", port)
	if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		logger.Error("relay stopped", "error", err)
		os.Exit(1)
	}
}
