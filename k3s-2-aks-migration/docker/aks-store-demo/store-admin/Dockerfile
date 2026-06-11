# ── Stage 1: Build ────────────────────────────────────────────────────────────
FROM node:24.14-alpine AS builder

WORKDIR /app

COPY package*.json ./
RUN npm ci

COPY . .
RUN npm run build

# ── Stage 2: Run ──────────────────────────────────────────────────────────────
# Same non-root nginx pattern as store-front.
# store-admin listens on port 8081 (configured in nginx.conf shipped with the service).
FROM nginxinc/nginx-unprivileged:1.27-alpine AS runner

ARG APP_VERSION=2.1.0
ARG BUILD_DATE
ARG GIT_SHA

LABEL org.opencontainers.image.title="aks-store-demo/store-admin" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="https://github.com/Azure-Samples/aks-store-demo"

ENV APP_VERSION=${APP_VERSION}

COPY --from=builder /app/dist /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/nginx.conf.template

RUN envsubst '${APP_VERSION}' < /etc/nginx/conf.d/nginx.conf.template \
    > /etc/nginx/conf.d/default.conf \
    && rm /etc/nginx/conf.d/nginx.conf.template

EXPOSE 8081

CMD ["nginx", "-g", "daemon off;"]
