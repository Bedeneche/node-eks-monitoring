# Base image: Node 22 on Alpine Linux (small). Node 18 is end-of-life, so we moved up.
FROM node:22-alpine

# All following commands run inside /app (created automatically)
WORKDIR /app

# Production mode: Express and libraries skip dev-only behaviour
ENV NODE_ENV=production

# Create a non-root user/group with FIXED numeric IDs (1001).
# Kubernetes can only verify "runAsNonRoot" when the user is a number.
RUN addgroup -S -g 1001 appgroup && adduser -S -u 1001 -G appgroup appuser

# Copy ONLY the dependency files first: Docker caches the npm layer
# and reuses it until package*.json changes (much faster rebuilds).
COPY --chown=appuser:appgroup package*.json ./

# Exact versions from package-lock.json, no dev dependencies (--production is deprecated)
RUN npm ci --omit=dev && npm cache clean --force \
    && rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx

# Now copy the application source (filtered by .dockerignore), owned by appuser
# directly -> no extra "chown -R" layer that duplicates every file.
COPY --chown=appuser:appgroup . .

# Drop root privileges for everything below (numeric ID on purpose)
USER 1001

# Documentation only: the app listens on 3000
EXPOSE 3000

# Docker-level health check (Kubernetes uses its own probes, this helps plain `docker run`)
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s \
  CMD wget -qO- http://127.0.0.1:3000/health || exit 1

# Run node directly (not via npm) so SIGTERM reaches the app and graceful shutdown works
CMD ["node", "app.js"]
