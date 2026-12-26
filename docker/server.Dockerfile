# syntax=docker/dockerfile:1
# Pinned by digest; Dependabot (.github/dependabot.yml) proposes updates.
FROM oven/bun:1.5.0-slim@sha256:87bb0c95059d336a4f0eeb75385e4035a6027e7323ac0d91587c2fa83e44123d AS deps
WORKDIR /app
COPY package.json bun.lock ./
COPY packages/shared/package.json packages/shared/
COPY apps/server/package.json apps/server/
# Bun's isolated linker gives each workspace its own node_modules of symlinks
# into node_modules/.bun, so the whole tree is carried over below.
RUN bun install --frozen-lockfile --production

FROM oven/bun:1.5.0-slim@sha256:87bb0c95059d336a4f0eeb75385e4035a6027e7323ac0d91587c2fa83e44123d
# poppler-utils: pdftotext/pdfinfo for PDF full text.
# No Chromium here: the browser fallback runs in its own container
# (`browser` in compose.yaml), away from the database and the keys.
RUN apt-get update \
  && apt-get install -y --no-install-recommends poppler-utils \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV NODE_ENV=production
COPY --from=deps /app ./
COPY packages/shared/src packages/shared/src
COPY apps/server/src apps/server/src
WORKDIR /app/apps/server
# Last, so a new commit doesn't invalidate the layers above. /health reports it.
ARG LOFU_COMMIT=dev
ENV LOFU_COMMIT=$LOFU_COMMIT
LABEL org.opencontainers.image.source="https://github.com/jcdiv47/lofu" \
      org.opencontainers.image.revision=$LOFU_COMMIT
USER bun
EXPOSE 8787
CMD ["bun", "src/main.ts"]
