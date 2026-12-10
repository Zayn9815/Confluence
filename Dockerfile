# Multi-stage Linux Swift 6 Dockerfile for Render Free Web Service (512 MB RAM)
# Builds Confluence's exact Packages/SignalEngine + TelegramBot with capped parallelism (-j 2)

FROM swift:6.0-noble AS builder

WORKDIR /workspace

# Copy only the pure-Swift SignalEngine package and TelegramBot package (keeps build context minimal)
COPY Packages/SignalEngine /workspace/Packages/SignalEngine
COPY TelegramBot /workspace/TelegramBot

WORKDIR /workspace/TelegramBot

# Cap Swift build parallelism to -j 2 so Render's free build container does not OOM
RUN swift build -c release -j 2 --product ConfluenceTelegramBot

# Minimal slim runtime image with tzdata (for DST-exact NY/London killzones) and CA certificates
FROM swift:6.0-noble-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    tzdata \
    libcurl4 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=builder /workspace/TelegramBot/.build/release/ConfluenceTelegramBot /app/ConfluenceTelegramBot

# Render sets PORT dynamically (defaulting to 10000 inside the app if unset)
ENV PORT=10000
EXPOSE 10000

ENTRYPOINT ["/app/ConfluenceTelegramBot"]
