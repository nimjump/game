# syntax=docker/dockerfile:1
FROM dhi.io/golang:1.27.5-debian13-dev@sha256:029af77882b878790548124838c9d1c039fd497263a2798f7cf3edfd772e2db3 AS builder

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o /out/nimjump-backend . \
    && mkdir -p /out/data /out/logs /out/replay-verifier

# Zero-shell distroless runtime (glibc + libstdc++ for Godot headless replay
# worker, CA certs + tzdata, ZERO /bin/sh, ZERO bash, ZERO apt/curl).
FROM dhi.io/static:20250419-glibc-debian13@sha256:d0c4f2aa83bcc606bbad05545c3733ae4f78ce3fada63222df6ccecf08c4fb55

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
