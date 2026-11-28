# CloudShelf server image: the Go binary plus FFmpeg (video, music loudness) and poppler (PDF search).
#   docker build -t cloudshelf .
# See docs/public/SETUP.md (SETUP.md in the public repo) and docker-compose.example.yml.
FROM golang:1.24 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
COPY internal ./internal
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/cloudshelf ./cmd/cloudshelf

FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg poppler-utils ca-certificates \
 && rm -rf /var/lib/apt/lists/*
# UID 1000 matches the first user on most Linux hosts, so bind-mounted files stay readable.
RUN useradd --create-home --uid 1000 cloudshelf \
 && mkdir -p /config /data /media \
 && chown cloudshelf:cloudshelf /config /data /media
COPY --from=build /out/cloudshelf /usr/local/bin/cloudshelf
USER cloudshelf
EXPOSE 8765
VOLUME ["/config", "/data"]
ENTRYPOINT ["cloudshelf"]
CMD ["-config", "/config/config.json"]
