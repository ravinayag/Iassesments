# ── Stage 1: Build (dependency install) ─────────────────────────────────────
# Using a build stage lets us install build-time tools (gcc, musl-dev for some
# wheels) separately from the runtime image.
FROM python:3.12.7-alpine AS builder

WORKDIR /app

# Install build dependencies for C-extension wheels (e.g. cryptography, grpcio)
RUN apk add --no-cache gcc musl-dev libffi-dev

COPY requirements.txt .

# Install into an explicit venv — isolates deps from system Python, makes
# COPY to runner stage clean and predictable.
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
RUN pip install --no-cache-dir -r requirements.txt

# ── Stage 2: Run ──────────────────────────────────────────────────────────────
# Upstream ran as root (no USER directive). We add appuser (UID 1000) to satisfy
# PSA restricted runAsNonRoot=true and match the securityContext in 10-rbac.yaml.
FROM python:3.12.7-alpine AS runner

ARG APP_VERSION=2.1.0
ARG BUILD_DATE
ARG GIT_SHA

LABEL org.opencontainers.image.title="aks-store-demo/ai-service" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/Azure-Samples/aks-store-demo"

ENV APP_VERSION=${APP_VERSION} \
    PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

# Copy virtualenv from builder (no pip needed at runtime)
COPY --from=builder /opt/venv /opt/venv

# Copy application source
COPY --chown=appuser:appuser . .

# Create non-root user — UID 1000 matches runAsUser in values-*-aks.yaml
RUN addgroup -S appuser && adduser -S -u 1000 -G appuser appuser \
    && chown -R appuser:appuser /app

USER appuser

EXPOSE 5001

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "5001", "--workers", "2"]
