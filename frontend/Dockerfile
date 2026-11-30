# Web image (Next.js standalone). Build context is frontend/:
#   docker build -t k2rag-web frontend
FROM node:24-slim AS deps
WORKDIR /app
RUN npm install -g pnpm@10.34.9
COPY package.json pnpm-lock.yaml ./
# postinstall copies the pdf.js assets, so the script must exist before install
COPY scripts/ ./scripts/
RUN pnpm install --frozen-lockfile

FROM deps AS build
COPY . .
# Rewrites are fixed at build time. In production Caddy sends /api straight to the api
# container; this value only matters when the web container is reached directly.
ARG API_ORIGIN=http://api:8000
ENV API_ORIGIN=$API_ORIGIN \
    NEXT_OUTPUT=standalone \
    NEXT_TELEMETRY_DISABLED=1
RUN pnpm build

FROM node:24-slim
WORKDIR /app
ENV NODE_ENV=production \
    HOSTNAME=0.0.0.0 \
    PORT=3000 \
    NEXT_TELEMETRY_DISABLED=1
COPY --from=build --chown=node:node /app/.next/standalone ./
COPY --from=build --chown=node:node /app/.next/static ./.next/static
COPY --from=build --chown=node:node /app/public ./public
USER node
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=3 \
    CMD ["node", "-e", "fetch('http://127.0.0.1:3000/').then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"]
CMD ["node", "server.js"]
