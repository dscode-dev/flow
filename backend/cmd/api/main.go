package main

import (
	"context"
	"errors"
	"flow.local/backend/internal/chat"
	"flow.local/backend/internal/eventspace"
	"flow.local/backend/internal/experiences"
	"flow.local/backend/internal/guestweb"
	"flow.local/backend/internal/identity"
	identityhttp "flow.local/backend/internal/identity/transport"
	"flow.local/backend/internal/media"
	"flow.local/backend/internal/participation"
	"flow.local/backend/internal/platform/config"
	"flow.local/backend/internal/platform/dependencies"
	"flow.local/backend/internal/platform/httpapi"
	"flow.local/backend/internal/platform/telemetry"
	"flow.local/backend/internal/social"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"sync/atomic"
	"syscall"
	"time"
)

func run(log *slog.Logger) error {
	c, err := config.Load()
	if err != nil {
		return err
	}
	identityConfig, err := identity.ParseConfig(os.Getenv)
	if err != nil {
		return err
	}
	if identityConfig.DevelopmentPhoneLoginEnabled() {
		log.Warn("development phone authentication enabled; no SMS is sent for the configured test number")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	shutdownTrace, err := telemetry.Setup(ctx, c.OTLPEndpoint, log)
	if err != nil {
		return errors.New("falha ao configurar telemetria")
	}
	defer func() {
		t, cancel := context.WithTimeout(context.Background(), c.ShutdownTimeout)
		defer cancel()
		_ = shutdownTrace(t)
	}()
	deps, err := dependencies.Open(ctx, c)
	if err != nil {
		return err
	}
	defer deps.Close()
	var draining atomic.Bool
	identityService := identity.NewService(ctx, deps.Postgres, identityConfig)
	identityHandler := identityhttp.New(identityService)
	experiencesConfig, err := experiences.ParseConfig(os.Getenv, identityConfig.HMACKey)
	if err != nil {
		return err
	}
	storageConfig, err := media.ParseStorageConfig(os.Getenv)
	if err != nil {
		return err
	}
	mediaService := media.New(deps.Postgres, media.NewStorage(storageConfig), experiencesConfig.UploadDaily)
	flowMediaConfig, err := media.ParseFlowConfig(os.Getenv)
	if err != nil {
		return err
	}
	mediaService.ConfigureFlows(flowMediaConfig)
	experiencesHandler := experiences.NewHandler(experiences.New(deps.Postgres, mediaService, experiencesConfig), mediaService, identityHandler, log)
	participationConfig, err := participation.ParseConfig(os.Getenv, identityConfig.HMACKey)
	if err != nil {
		return err
	}
	participationHandler := participation.NewHandler(participation.New(deps.Postgres, participationConfig), identityHandler)
	socialConfig, err := social.ParseConfig(os.Getenv, identityConfig.HMACKey)
	if err != nil {
		return err
	}
	socialService := social.New(deps.Postgres, mediaService, socialConfig)
	socialHandler := social.NewHandler(socialService, identityHandler)
	spaceHandler := eventspace.NewHandler(socialService, identityHandler)
	chatConfig, err := chat.ParseConfig(identityConfig.HMACKey)
	if err != nil {
		return err
	}
	chatHandler := chat.NewHandler(chat.New(deps.Postgres, chatConfig), identityHandler)
	defer chatHandler.Shutdown()
	server := &http.Server{Addr: c.Address, Handler: httpapi.New(log, deps, c.MaxBodyBytes, c.DependencyTimeout, draining.Load, identityHandler.Register, experiencesHandler.Register, participationHandler.Register, guestweb.New(participationConfig.InviteOrigin).Register, socialHandler.Register, spaceHandler.Register, chatHandler.Register), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 * 1024}
	done := make(chan error, 1)
	go func() {
		log.Info("api starting", "address", c.Address, "environment", c.Environment)
		done <- server.ListenAndServe()
	}()
	select {
	case err := <-done:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
		return nil
	case <-ctx.Done():
	}
	draining.Store(true)
	chatHandler.Shutdown()
	shutdown, cancel := context.WithTimeout(context.Background(), c.ShutdownTimeout)
	defer cancel()
	if err := server.Shutdown(shutdown); err != nil {
		_ = server.Close()
		return errors.New("prazo de encerramento excedido")
	}
	log.Info("api stopped")
	return nil
}
func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := run(log); err != nil {
		log.Error("api failed", "reason", err.Error())
		os.Exit(1)
	}
}
