# syntax=docker/dockerfile:1
# The web app production serves. nsh packages the site first (CI's "Web image"
# job, or `nsh package App.tsx --target web` in apps/reader); this only adds
# it to a web server.
# Pinned by digest; Dependabot (.github/dependabot.yml) proposes updates.
FROM caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0
COPY docker/Caddyfile /etc/caddy/Caddyfile
COPY apps/reader/.nsh/out/lofu /srv
ARG LOFU_COMMIT=dev
LABEL org.opencontainers.image.source="https://github.com/jcdiv47/lofu" \
      org.opencontainers.image.revision=$LOFU_COMMIT
USER nobody
EXPOSE 8790
