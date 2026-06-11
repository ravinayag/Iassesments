# ── Stage 1: Build ────────────────────────────────────────────────────────────
# CGO_ENABLED=0 produces a fully static binary — no libc dependency in runner.
# -trimpath: removes local build paths from binary (security hygiene).
# -ldflags="-s -w": strips debug info + DWARF tables, reducing image size ~30%.
FROM golang:1.24-alpine AS builder

WORKDIR /app

ARG APP_VERSION=2.1.0

COPY go.mod go.sum ./
RUN go mod download

COPY . .

RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build \
      -trimpath \
      -ldflags="-s -w -X main.version=${APP_VERSION}" \
      -o /app/main .

# ── Stage 2: Run ──────────────────────────────────────────────────────────────
# distroless/static contains: ca-certificates, tzdata, /etc/passwd — nothing else.
# No shell, no package manager, no attack surface.
# :nonroot tag sets USER 65532 (nonroot) — satisfies PSA restricted runAsNonRoot.
FROM gcr.io/distroless/static-debian12:nonroot AS runner

ARG APP_VERSION=2.1.0
ARG BUILD_DATE
ARG GIT_SHA

LABEL org.opencontainers.image.title="aks-store-demo/makeline-service" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/Azure-Samples/aks-store-demo"

ENV APP_VERSION=${APP_VERSION}

COPY --from=builder /app/main /app/main

# distroless:nonroot sets USER 65532 automatically — no USER directive needed.

EXPOSE 3001

ENTRYPOINT ["/app/main"]
