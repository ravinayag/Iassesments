# ── Stage 1: Build ────────────────────────────────────────────────────────────
# Upstream used npm install (non-deterministic). npm ci is reproducible and
# fails fast if package-lock.json is out of sync.
FROM node:24.14-alpine AS builder

WORKDIR /app

COPY package*.json ./
RUN npm ci

COPY . .
RUN npm run build

# ── Stage 2: Run ──────────────────────────────────────────────────────────────
# Upstream used nginx:stable-alpine-slim whose master process runs as root.
# nginxinc/nginx-unprivileged runs entirely as UID 101 — compatible with
# PSA restricted (runAsNonRoot: true) without any extra USER directive.
FROM nginxinc/nginx-unprivileged:1.27-alpine AS runner

ARG APP_VERSION=2.1.0
ARG BUILD_DATE
ARG GIT_SHA

LABEL org.opencontainers.image.title="aks-store-demo/store-front" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/Azure-Samples/aks-store-demo"

ENV APP_VERSION=${APP_VERSION}

# Copy built assets and nginx template
COPY --from=builder /app/dist /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/nginx.conf.template

# Substitute APP_VERSION into nginx config at build time
RUN envsubst '${APP_VERSION}' < /etc/nginx/conf.d/nginx.conf.template \
    > /etc/nginx/conf.d/default.conf \
    && rm /etc/nginx/conf.d/nginx.conf.template

# nginxinc/nginx-unprivileged listens on 8080 by default (no privileged port)
EXPOSE 8080

CMD ["nginx", "-g", "daemon off;"]
