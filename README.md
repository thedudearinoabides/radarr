# Radarr for Docker

A small, hardened, multi-arch (linux/amd64, linux/arm64) container image of
[Radarr](https://radarr.video), built from the official upstream release on
native runners (no emulation), vulnerability-scanned, signed, and published
to GHCR as `ghcr.io/thedudearinoabides/radarr`.

Not affiliated with or supported by the Radarr project. Please report Radarr
bugs upstream, and problems with this image here.

## What is in the image

- Alpine Linux (latest stable, pinned by digest) with pending security
  updates applied at build time.
- Only the runtime libraries Radarr's self-contained .NET build needs:
  `libstdc++`, `libgcc`, OpenSSL, zlib, `icu-libs` with full ICU data
  (globalization works for every language), `sqlite-libs`,
  `ca-certificates` and `tzdata`. The package manager is removed after
  install, and .NET debugging files, source maps and Radarr's own updater
  are left out.
- Radarr's official `linux-musl-core` release in `/app/radarr`, owned by root
  and not writable by the app. The built-in updater is removed and Radarr is
  told updates come from Docker (`package_info`, `UpdateMethod=docker`), since
  the image is immutable: new releases arrive as new images.
- Runs as a non-root user (UID/GID 65532 by default, any UID/GID with
  `--user`). No setuid or setgid files. Root has no login shell.
- Works with a read-only root file system and no capabilities. Only `/config`
  (and a `/tmp` tmpfs) need to be writable.
- `DOTNET_EnableDiagnostics=0`: no .NET debugging or profiling sockets.
- A `HEALTHCHECK` on `http://127.0.0.1:7878/ping`, using BusyBox `wget`
  already in the image.

## How the image is made

The [build workflow](.github/workflows/build.yaml), which calls the shared
[container-ci](https://github.com/thedudearinoabides/container-ci) pipeline, runs on every push and pull
request, daily, and on demand:

1. Asks the GitHub API for the latest release of `Radarr/Radarr` and reads
   the SHA-256 digest GitHub records for each `linux-musl-core` tarball. The
   version, download URL and digest are validated before use.
2. Builds the [Dockerfile](Dockerfile) for each architecture on its own
   native runner (`ubuntu-24.04` and `ubuntu-24.04-arm`). BuildKit downloads
   the tarball with `ADD --checksum`, so the build fails if it does not match
   the published digest. Radarr is unpacked in a throwaway stage and only its
   files are copied into the final image.
3. **Fails the run if Trivy finds any fixable vulnerability rated MEDIUM or
   higher outside Radarr's own files.** Radarr's files (listed in
   [.trivy-vendor-paths](.trivy-vendor-paths), including the .NET runtime and
   libraries bundled in the upstream release) only change with a new Radarr
   release, so they do not block the build; they are still scanned and
   reported.
4. Runs the image with the hardened options below (read-only, no
   capabilities, no privilege escalation, an arbitrary non-root UID, an empty
   `/config`) and waits for `GET /ping` to return 200. A runtime report
   (processes and their user, listening sockets, setuid files, writable
   paths, image size) goes to the run summary and the run's artifacts.
5. On `main` only, in a protected environment: pushes each architecture by
   digest (after checking it is the exact image that was tested) with an
   SPDX SBOM attestation and a signed `vuln` attestation of the full scan,
   then creates the multi-arch manifest, tags it, and signs it with Sigstore
   (keyless, tied to this repository's workflow).

On the daily schedule, if the newest Radarr version is already published,
nothing is rebuilt: the published image is rescanned with the latest
vulnerability database, with the same report and gate. A failed run never
touches the tags already published.

## Tags

| Tag | Meaning |
|---|---|
| `latest` | newest Radarr release |
| `<major>` e.g. `7` | newest release in that major version |
| `<version>` e.g. `7.0.3.10918` | that Radarr release |
| `<version>-<yyyymmdd>` | a specific build, for pinning and rollback |

## Verify before running

The signature:

```sh
cosign verify ghcr.io/thedudearinoabides/radarr:latest \
  --certificate-identity-regexp '^https://github\.com/thedudearinoabides/container-ci/\.github/workflows/image\.yaml@' \
  --certificate-github-workflow-repository thedudearinoabides/radarr \
  --certificate-github-workflow-ref refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

The SBOM attestation (GitHub artifact attestations):

```sh
gh attestation verify oci://ghcr.io/thedudearinoabides/radarr:latest \
  --owner thedudearinoabides --predicate-type https://spdx.dev/Document/v2.3
```

## Known vulnerabilities

Every image is scanned in full, including Radarr's bundled .NET runtime and
libraries, and the results are published so you can decide for yourself:

- each run's summary has a table of findings by severity, split into
  Radarr's own files and everything else;
- the repository's **Security** tab lists every finding;
- every published image carries a signed vulnerability attestation:

  ```sh
  cosign verify-attestation --type vuln \
    --certificate-identity-regexp '^https://github\.com/thedudearinoabides/container-ci/\.github/workflows/image\.yaml@' \
    --certificate-github-workflow-repository thedudearinoabides/radarr \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    ghcr.io/thedudearinoabides/radarr:latest | jq -r .payload | base64 -d | jq .predicate
  ```

Findings in Radarr's own files (for example a NuGet library or the .NET
runtime shipped in the release) can only be fixed by a new Radarr release, so
they are reported but do not block a release. Fixable findings anywhere else
(the Alpine packages) do.

## Run

```sh
docker run -d --name radarr \
  --user 99:100 \
  --read-only \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  --tmpfs /tmp \
  -p 7878:7878 \
  -e TZ=America/New_York \
  -v /path/to/radarr/config:/config \
  -v /path/to/data:/data \
  -v /path/to/downloads:/downloads \
  -v /path/to/movies:/movies \
  --restart unless-stopped \
  ghcr.io/thedudearinoabides/radarr:latest
```

The directory mounted at `/config` must be writable by the UID/GID given to
`--user` (here `99:100`). The media and download directories need the
permissions Radarr needs to import and rename files. Radarr's web UI is on
port 7878.

Compose:

```yaml
services:
  radarr:
    image: ghcr.io/thedudearinoabides/radarr:latest
    user: "99:100"
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    tmpfs: [/tmp]
    ports: ["7878:7878"]
    environment:
      TZ: America/New_York
    volumes:
      - /path/to/radarr/config:/config
      - /path/to/data:/data
      - /path/to/downloads:/downloads
      - /path/to/movies:/movies
    restart: unless-stopped
```

Coming from another Radarr image: stop it, point `/config` at the same
directory (it holds `config.xml` and `radarr.db`), and make sure that
directory is owned by the UID/GID you run this image with.
