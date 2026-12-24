# syntax=docker/dockerfile:1
FROM node:22-bookworm-slim AS builder
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
COPY package.json package-lock.json* ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN npm run build

# Zero-shell distroless Node 22 runtime (ZERO /bin/sh, ZERO bash, ZERO npm/apt).
FROM gcr.io/distroless/nodejs22-debian12:nonroot
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    HOSTNAME=0.0.0.0 \
    ADMIN_PORT=3001 \
    ADMIN_BASE_PATH=/admin
COPY --from=builder --chown=65532:65532 /app /app
USER 65532:65532
EXPOSE 3001
CMD ["/app/node_modules/next/dist/bin/next", "start", "-H", "0.0.0.0", "-p", "3001"]
