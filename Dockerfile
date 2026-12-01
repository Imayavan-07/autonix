FROM node:22-alpine AS frontend-builder

WORKDIR /build
COPY frontend/package.json ./
RUN npm install --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    AUTONIX_PORT=8080 \
    AUTONIX_HOST=0.0.0.0 \
    AUTONIX_INTERVAL_SEC=300 \
    AUTONIX_DRY_RUN=false \
    AUTONIX_DATA_DIR=/app/state/data \
    AUTONIX_LOG_DIR=/app/state/logs \
    AUTONIX_REPORT_DIR=/app/reports \
    AUTONIX_STATE_DIR=/app/state

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    dnsutils \
    iproute2 \
    iputils-ping \
    jq \
    procps \
    python3 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY bin/ /app/bin/
COPY lib/ /app/lib/
COPY config/ /app/config/
COPY backend/ /app/backend/
COPY --from=frontend-builder /build/dist /app/frontend/dist

RUN chmod +x /app/bin/*.sh /app/lib/*.sh /app/backend/server.py \
    && mkdir -p /app/state/data /app/state/logs /app/reports

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD curl -fsS http://127.0.0.1:8080/api/health >/dev/null || exit 1

CMD ["python3", "/app/backend/server.py"]
