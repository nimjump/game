# syntax=docker/dockerfile:1
FROM dhi.io/node:22-debian13-dev@sha256:bd7709fa5850d48c4d377bd7457eff52ce0395a42f828f4b6fb437d0e8fb9c65 AS builder
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
COPY package.json package-lock.json* ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN npm run build

# Zero-shell distroless Node 22 runtime (ZERO /bin/sh, ZERO bash, ZERO npm/apt).
FROM dhi.io/node:22-debian13@sha256:79529c90a85be4f1804a6d80e5d5651410c0c1f834d3b2899e4deb57975690d3
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    HOSTNAME=0.0.0.0 \
    ADMIN_PORT=3001 \
    ADMIN_BASE_PATH=/admin
COPY --from=builder --chown=65532:65532 /app /app
USER 65532:65532
EXPOSE 3001
ENTRYPOINT ["node"]
CMD ["/app/node_modules/next/dist/bin/next", "start", "-H", "0.0.0.0", "-p", "3001"]
