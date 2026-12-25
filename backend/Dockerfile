# syntax=docker/dockerfile:1
FROM golang:1.27.4-bookworm AS builder

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o /out/nimjump-backend . \
    && mkdir -p /out/data /out/logs /out/replay-verifier

# Zero-shell distroless runtime (glibc + libstdc++ for Godot headless replay
# worker, CA certs + tzdata, ZERO /bin/sh, ZERO bash, ZERO apt/curl).
FROM gcr.io/distroless/cc-debian12:nonroot

WORKDIR /app
COPY --from=builder /out/nimjump-backend /app/nimjump-backend
COPY --from=builder /usr/bin/stdbuf /usr/bin/stdbuf
COPY --from=builder /usr/libexec/coreutils/libstdbuf.so /usr/libexec/coreutils/libstdbuf.so
COPY --from=builder --chown=65532:65532 /out/data /app/data
COPY --from=builder --chown=65532:65532 /out/logs /app/logs
COPY --from=builder --chown=65532:65532 /out/replay-verifier /app/replay-verifier

USER 65532:65532
ENV GOGC=100 \
    GOMEMLIMIT=40MiB
EXPOSE 8080

ENTRYPOINT ["/app/nimjump-backend"]
