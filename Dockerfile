# Radarr on Alpine (musl), minimal and hardened.
#
# CI resolves the newest Radarr release from the GitHub API and passes the
# per-architecture musl tarball URL and its published SHA-256 as build args.
# BuildKit verifies the download against that checksum before anything else
# runs. Radarr is unpacked in a throwaway stage; the final image only gets
# Radarr's files (owned by root, read-only for the app) and the few Alpine
# libraries it needs at runtime.

FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS base

FROM base AS fetch
ARG RADARR_URL
ARG RADARR_SHA256
ARG RADARR_VERSION
ADD --checksum=sha256:${RADARR_SHA256} ${RADARR_URL} /tmp/radarr.tar.gz
# - the built-in updater is removed: the image is immutable, new releases
#   come as new images (package_info tells Radarr the same thing);
# - debug symbols are dropped;
# - everything is owned by root and not writable by the app user.
RUN set -eu; \
    mkdir -p /app/radarr/bin; \
    tar -xzf /tmp/radarr.tar.gz -C /app/radarr/bin --strip-components=1; \
    rm -rf /tmp/radarr.tar.gz /app/radarr/bin/Radarr.Update; \
    find /app/radarr -name '*.pdb' -delete; \
    printf 'UpdateMethod=docker\nBranch=master\nPackageVersion=%s\nPackageAuthor=[thedudearinoabides/radarr](https://github.com/thedudearinoabides/radarr)\n' \
      "${RADARR_VERSION}" > /app/radarr/package_info; \
    chown -R 0:0 /app/radarr; \
    chmod -R u=rwX,go=rX /app/radarr; \
    test -x /app/radarr/bin/Radarr

FROM base

ARG RADARR_VERSION
# Changes every CI run so the package-upgrade layer is never served stale
# from the build cache and new Alpine security fixes land on every build.
ARG APK_REFRESH=manual

# Runtime libraries for the self-contained .NET build of Radarr: the C++
# runtime, ICU (full data, so globalization works for every language),
# SQLite, CA certificates and time zones. Versions float within the major
# release of this Alpine branch (~) so security fixes are picked up; the CA
# and time zone data only ever move forward (>=). Exact versions are in the
# SBOM attached to every image.
RUN set -eu; \
    echo "apk refresh ${APK_REFRESH}" >/dev/null; \
    apk upgrade --no-cache; \
    apk add --no-cache \
      "ca-certificates>=20261020" \
      icu-data-full~78 \
      icu-libs~78 \
      libgcc~15 \
      libstdc++~15 \
      sqlite-libs~3 \
      "tzdata>=2026f"; \
    echo 'radarr:x:65532:65532:radarr:/config:/sbin/nologin' >> /etc/passwd; \
    echo 'radarr:x:65532:' >> /etc/group; \
    sed -i 's#^root:x:0:0:root:/root:/bin/sh$#root:x:0:0:root:/root:/sbin/nologin#' /etc/passwd; \
    mkdir -p /config; \
    chown 65532:65532 /config; \
    rm -rf /var/cache/apk/* /root/.cache

COPY --from=fetch /app/radarr /app/radarr

ENV RADARR_VERSION=${RADARR_VERSION} \
    DOTNET_EnableDiagnostics=0 \
    DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=false \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    XDG_CONFIG_HOME=/config/.config \
    TMPDIR=/tmp \
    PGGSSENCMODE=disable

USER 65532:65532
WORKDIR /config
VOLUME ["/config"]
EXPOSE 7878

HEALTHCHECK --interval=60s --timeout=10s --start-period=2m --retries=3 \
  CMD ["wget", "-q", "--spider", "http://127.0.0.1:7878/ping"]

ENTRYPOINT ["/app/radarr/bin/Radarr", "-nobrowser", "-data=/config"]
