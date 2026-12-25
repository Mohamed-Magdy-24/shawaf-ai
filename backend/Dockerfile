# Multi-stage Dockerfile for Shawaf AI Edge Daemon (edged)
FROM golang:1.26.12-alpine@sha256:d8fb4fff81351d1107e8cf6e1e542e556dcb78bb55e70631c65813e4a4e685dd AS builder

WORKDIR /build

COPY go.mod go.sum ./
RUN go mod download

COPY . .
ARG VERSION=dev
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -ldflags="-w -s -X github.com/industrial-ai/surveillance/backend/internal/presentation/httpapi.Version=${VERSION}" -o /bin/edged ./cmd/edged

FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

RUN apk upgrade --no-cache && apk add --no-cache ffmpeg

WORKDIR /app
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY --from=builder /bin/edged /app/edged

EXPOSE 8080 8443 50051

USER 10001:10001
ENTRYPOINT ["/app/edged"]
