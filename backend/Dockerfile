# Multi-stage Dockerfile for Shawaf AI Edge Daemon (edged)
FROM golang:1.26.11-alpine@sha256:ecb67f987aa1a57794c91d19ade7ae0209f2f0f5496aaef9e6ae85ddf92d02ab AS builder

WORKDIR /build

COPY go.mod go.sum ./
RUN go mod download

COPY . .
ARG VERSION=dev
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -ldflags="-w -s -X github.com/industrial-ai/surveillance/backend/internal/presentation/httpapi.Version=${VERSION}" -o /bin/edged ./cmd/edged

FROM alpine:3.20@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc

RUN apk upgrade --no-cache && apk add --no-cache ffmpeg

WORKDIR /app
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY --from=builder /bin/edged /app/edged

EXPOSE 8080 8443 50051

USER 10001:10001
ENTRYPOINT ["/app/edged"]
