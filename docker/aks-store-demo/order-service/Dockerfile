# ── Stage 1: Build ────────────────────────────────────────────────────────────
# Upstream was SINGLE-STAGE — npm, package.json, dev dependencies all shipped
# in the production image. This multi-stage build produces a lean runtime image.
FROM node:24.14-alpine AS builder

WORKDIR /app

ARG APP_VERSION=2.1.0

COPY package*.json ./
# npm ci --omit=dev: reproducible install, no devDependencies in output
RUN npm ci --omit=dev

COPY . .

# ── Stage 2: Run ──────────────────────────────────────────────────────────────
# node:alpine ships the `node` user (UID 1000) — no adduser needed.
FROM node:24.14-alpine AS runner

ARG APP_VERSION=2.1.0
ARG BUILD_DATE
ARG GIT_SHA

LABEL org.opencontainers.image.title="aks-store-demo/order-service" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/Azure-Samples/aks-store-demo"

ENV APP_VERSION=${APP_VERSION} \
    NODE_ENV=production

WORKDIR /app

# Copy only production dependencies + source from builder
COPY --from=builder --chown=node:node /app/node_modules ./node_modules
COPY --chown=node:node . .

# Drop to non-root for runtime (PSA restricted: runAsNonRoot=true, runAsUser=1000)
USER node

EXPOSE 3000

CMD ["npm", "start"]
