# ── Stage 1: Build ────────────────────────────────────────────────────────────
# Upstream used rust:1.82.0 → debian:bookworm-slim, needing apt-get wget + libssl
# because the binary was dynamically linked. musl target produces a fully static
# binary that needs no runtime libc, so the runner is distroless with no apt-get.
FROM rust:1.82.0 AS builder

# Install musl toolchain for static binary compilation
RUN rustup target add x86_64-unknown-linux-musl \
    && apk add --no-cache musl-tools 2>/dev/null || \
       apt-get update && apt-get install -y musl-tools && rm -rf /var/lib/apt/lists/*

ARG APP_VERSION=2.1.0

WORKDIR /product-service

# Cache dependency layer — copy manifests first
COPY Cargo.toml Cargo.lock ./
# Dummy src to satisfy cargo (avoids rebuilding deps on src-only changes)
RUN mkdir src && echo 'fn main() {}' > src/main.rs
RUN cargo build --release --target x86_64-unknown-linux-musl; \
    rm -rf src

# Build real source
COPY src ./src
RUN touch src/main.rs && \
    cargo build --release --target x86_64-unknown-linux-musl

# ── Stage 2: Run ──────────────────────────────────────────────────────────────
# Static binary + distroless = no wget, no libssl, no shell required.
# Eliminates the upstream apt-get layer entirely.
FROM gcr.io/distroless/static-debian12:nonroot AS runner

ARG APP_VERSION=2.1.0
ARG BUILD_DATE
ARG GIT_SHA

LABEL org.opencontainers.image.title="aks-store-demo/product-service" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/Azure-Samples/aks-store-demo"

ENV APP_VERSION=${APP_VERSION}

COPY --from=builder /product-service/target/x86_64-unknown-linux-musl/release/product-service /app/product-service

# distroless:nonroot (UID 65532) — satisfies PSA restricted runAsNonRoot.

EXPOSE 3002

ENTRYPOINT ["/app/product-service"]
