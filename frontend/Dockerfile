# nginx "unprivileged" variant: runs as uid 101 and listens on 8080 (no root, no NET_BIND_SERVICE).
FROM nginxinc/nginx-unprivileged:1.31-alpine-slim@sha256:a8cb0f33d51fa107c96fd2bd3a71aaf564ec131e9d2bdf8700944f0ed8b170d7
# Security patches that the upstream image doesn't have yet (e.g. nginx 1.30.7, musl, zlib).
USER root
RUN apk upgrade --no-cache
# Files owned by root and read-only for nginx: a compromised nginx cannot deface the site.
COPY --chown=root:root --chmod=644 nginx.conf /etc/nginx/conf.d/default.conf
COPY --chown=root:root --chmod=755 public/ /usr/share/nginx/html/
USER 101
EXPOSE 8080
