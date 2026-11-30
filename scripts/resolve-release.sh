#!/usr/bin/env bash
# Ask the GitHub API for the newest Radarr release and print version, major,
# and the musl download URL and SHA-256 for each architecture as GitHub
# Actions outputs. Everything is validated before it reaches a shell or tag.
set -euo pipefail

API="https://api.github.com/repos/Radarr/Radarr/releases/latest"
PREFIX="https://github.com/Radarr/Radarr/releases/download/"

auth=()
if [ -n "${GH_TOKEN:-}" ]; then auth=(-H "Authorization: Bearer ${GH_TOKEN}"); fi
json="$(curl -fsS --retry 5 --retry-delay 5 -H "Accept: application/vnd.github+json" "${auth[@]}" "$API")"

[ "$(jq -r '.draft' <<<"$json")" = false ] || { echo "latest release is a draft" >&2; exit 1; }
[ "$(jq -r '.prerelease' <<<"$json")" = false ] || { echo "latest release is a prerelease" >&2; exit 1; }

tag="$(jq -r '.tag_name // empty' <<<"$json")"
version="${tag#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad version: $tag" >&2; exit 1; }
major="${version%%.*}"

asset() {
  local arch="$1" name url digest
  name="Radarr.master.${version}.linux-musl-core-${arch}.tar.gz"
  url="$(jq -r --arg n "$name" '.assets[] | select(.name == $n) | .browser_download_url' <<<"$json")"
  digest="$(jq -r --arg n "$name" '.assets[] | select(.name == $n) | .digest // empty' <<<"$json")"
  [ "$url" = "${PREFIX}v${version}/${name}" ] || { echo "unexpected download URL for ${arch}: ${url:-none}" >&2; exit 1; }
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "missing or bad digest for ${arch}: ${digest:-none}" >&2; exit 1; }
  echo "url_${2}=${url}"
  echo "sha256_${2}=${digest#sha256:}"
}

{
  echo "version=$version"
  echo "major=$major"
  asset x64 amd64
  asset arm64 arm64
} | tee -a "${GITHUB_OUTPUT:-/dev/stdout}"
