package main

import (
	"context"
	"flag"
	"log"
	"os"
	"os/signal"
	"syscall"

	"github.com/sblocktechnologies/cloudshelf/internal/server"
)

func main() {
	configPath := flag.String("config", "config.json", "path to JSON configuration")
	flag.Parse()
	cfg, err := server.LoadConfig(*configPath)
	if err != nil {
		log.Fatal(err)
	}
	app, err := server.NewForServing(cfg)
	if err != nil {
		log.Fatal(err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	err = app.RunContext(ctx)
	closeErr := app.Close()
	if err != nil {
		log.Fatal(err)
	}
	if closeErr != nil {
		log.Fatal(closeErr)
	}
}
