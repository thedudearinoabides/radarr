# Radarr on Alpine (musl), minimal and hardened.
#
# CI resolves the newest Radarr release from the GitHub API and passes the
# version, architecture and the SHA-256 GitHub publishes for that musl
# tarball as build args.
# BuildKit verifies the download against that checksum before anything else
# runs. Radarr is unpacked in a throwaway stage; the final image only gets
# Radarr's files (owned by root, read-only for the app) and the few Alpine
# libraries it needs at runtime.

FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS base

FROM base AS fetch
ARG RADARR_VERSION
# x64 or arm64, as in Radarr's release file names
ARG RADARR_ARCH
ARG RADARR_SHA256
ADD --checksum=sha256:${RADARR_SHA256} https://github.com/Radarr/Radarr/releases/download/v${RADARR_VERSION}/Radarr.master.${RADARR_VERSION}.linux-musl-core-${RADARR_ARCH}.tar.gz /tmp/radarr.tar.gz
# - the built-in updater is removed: the image is immutable, new releases
#   come as new images (package_info tells Radarr the same thing);
# - debugging aids are dropped: .pdb symbols, browser source maps for the
#   web UI, and the .NET crash-dump and debugger support files (createdump,
#   libmscordaccore.so, libmscordbi.so), none of which Radarr loads;
# - everything is owned by root and not writable by the app user.
RUN set -eu; \
    mkdir -p /app/radarr/bin; \
    tar -xzf /tmp/radarr.tar.gz -C /app/radarr/bin --strip-components=1; \
    rm -rf /tmp/radarr.tar.gz /app/radarr/bin/Radarr.Update; \
    find /app/radarr -type f \( -name '*.pdb' -o -name '*.js.map' -o -name '*.css.map' \) -delete; \
    rm -f /app/radarr/bin/createdump /app/radarr/bin/libmscordaccore.so /app/radarr/bin/libmscordbi.so; \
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
# runtime, OpenSSL, zlib, ICU (full data, so globalization works for every
# language), SQLite, CA certificates and time zones. Versions float within the major
# release of this Alpine branch (~) so security fixes are picked up; the CA
# and time zone data only ever move forward (>=). Exact versions are in the
# SBOM attached to every image. Once the packages are in, the package
# manager itself and BusyBox's TLS helper (wget is only used for the local
# health check) are removed: the image is never updated in place. The
# package database stays, so scanners still see every installed package.
RUN set -eu; \
    echo "apk refresh ${APK_REFRESH}" >/dev/null; \
    apk upgrade --no-cache; \
    apk add --no-cache \
      "ca-certificates>=20261020" \
      icu-data-full~78 \
      icu-libs~78 \
      libgcc~15 \
      libssl3~3 \
      libstdc++~15 \
      sqlite-libs~3 \
      zlib~1 \
      "tzdata>=2026f"; \
    echo 'radarr:x:65532:65532:radarr:/config:/sbin/nologin' >> /etc/passwd; \
    echo 'radarr:x:65532:' >> /etc/group; \
    sed -i -e 's#^root:x:0:0:root:/root:/bin/sh$#root:x:0:0:root:/root:/sbin/nologin#' \
      -e '/^sync:/d' -e '/^shutdown:/d' -e '/^halt:/d' /etc/passwd; \
    mkdir -p /config; \
    chown 65532:65532 /config; \
    apk del --no-cache apk-tools ssl_client; \
    rm -rf /var/cache/apk/* /etc/apk/cache /root/.cache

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
