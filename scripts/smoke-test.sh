#!/usr/bin/env bash
# Run the built image exactly the way the README says to (read-only root
# file system, no capabilities, no privilege escalation, arbitrary non-root
# UID/GID, empty /config) and wait for Radarr's /ping to answer. Then write a
# runtime report: what runs and as whom, what listens, what has elevated
# rights, and how big the image is.
# Usage: smoke-test.sh <image>
set -euo pipefail

image="$1"
name="radarr-smoke"
report="runtime-report.md"
port=17878
config="$(mktemp -d)"
chown 1000:1000 "$config" 2>/dev/null || sudo chown 1000:1000 "$config"

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; sudo rm -rf "$config" 2>/dev/null || rm -rf "$config" || true; }
trap cleanup EXIT

docker rm -f "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" \
  --read-only \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  --user 1000:1000 \
  --tmpfs /tmp \
  -v "$config:/config" \
  -p "127.0.0.1:${port}:7878" \
  "$image" >/dev/null

start=$SECONDS
deadline=$((SECONDS + 180))
until code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/ping")" && [ "$code" = 200 ]; do
  if ! docker inspect -f '{{.State.Running}}' "$name" | grep -q true; then
    echo "container exited" >&2; docker logs --tail 200 "$name" >&2; exit 1
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "/ping did not return 200 within 3 minutes (last HTTP code: ${code:-none})" >&2
    docker logs --tail 200 "$name" >&2
    exit 1
  fi
  sleep 3
done
elapsed=$((SECONDS - start))
echo "/ping answered HTTP 200 after ${elapsed}s"

# The image's own HEALTHCHECK command must work too.
docker exec "$name" wget -q --spider http://127.0.0.1:7878/ping
health=ok

# Give Radarr a moment to finish start-up tasks, then make sure it stayed up
# and did not log errors about writing where it should not.
sleep 15
docker inspect -f '{{.State.Running}}' "$name" | grep -q true || { echo "container stopped after start" >&2; docker logs --tail 200 "$name" >&2; exit 1; }
if docker logs "$name" 2>&1 | grep -E 'Read-only file system|UnauthorizedAccessException|Access to the path .* is denied'; then
  echo "Radarr tried to write outside /config or /tmp" >&2
  exit 1
fi

x() { docker exec "$name" sh -c "$1" 2>/dev/null || true; }
arch="$(x 'uname -m')"
procs="$(x 'ps -o user,pid,args')"
listen="$(x 'netstat -ltnu')"
setuid="$(x 'find / -xdev -perm /6000 -type f 2>/dev/null')"
setuid_count="$(printf '%s' "$setuid" | grep -c . || true)"
size="$(docker image inspect -f '{{.Size}}' "$image")"
id_line="$(x 'id')"
writable="$(docker exec -i "$name" sh 2>/dev/null <<'PROBE' || true
for d in / /app /app/radarr /app/radarr/bin /etc /usr /var /config /tmp; do
  if touch "$d/.w" 2>/dev/null; then rm -f "$d/.w"; echo "$d writable"; else echo "$d read-only"; fi
done
PROBE
)"

{
  echo "### Runtime report (${arch})"
  echo
  echo "- run options: \`--read-only --cap-drop ALL --security-opt no-new-privileges --user 1000:1000 --tmpfs /tmp -v <empty dir>:/config\`"
  echo "- \`GET /ping\`: HTTP 200 after ${elapsed}s; HEALTHCHECK command: ${health}"
  echo "- process identity: \`${id_line}\`"
  echo "- setuid/setgid files: ${setuid_count}"
  echo "- image size (uncompressed): $((size / 1024 / 1024)) MiB"
  echo
  echo "<details><summary>Running processes</summary>"; echo; echo '```'; echo "$procs"; echo '```'; echo "</details>"
  echo "<details><summary>Listening sockets</summary>"; echo; echo '```'; echo "$listen"; echo '```'; echo "</details>"
  echo "<details><summary>setuid / setgid files</summary>"; echo; echo '```'; echo "${setuid:-none}"; echo '```'; echo "</details>"
  echo "<details><summary>Writable paths</summary>"; echo; echo '```'; echo "$writable"; echo '```'; echo "</details>"
  echo "<details><summary>Capabilities of PID 1</summary>"; echo; echo '```'
  x "grep -E 'Cap(Inh|Prm|Eff|Bnd|Amb)|NoNewPrivs' /proc/1/status"
  echo '```'; echo "</details>"
  echo "<details><summary>Accounts with a login shell</summary>"; echo; echo '```'
  x "awk -F: '\$7 !~ /(nologin|false)\$/ {print \$1\":\"\$7}' /etc/passwd"
  echo '```'; echo "</details>"
  echo "<details><summary>Alpine packages</summary>"; echo; echo '```'
  x "awk -F: '/^P:/ {p=\$2} /^V:/ {print p\"-\"\$2}' /lib/apk/db/installed | sort"
  echo '```'; echo "</details>"
  echo "<details><summary>Disk use</summary>"; echo; echo '```'
  x "du -sh /app/radarr /usr /lib /etc 2>/dev/null"
  echo '```'; echo "</details>"
} > "$report"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then cat "$report" >> "$GITHUB_STEP_SUMMARY"; fi
cat "$report"

if [ "$(x 'id -u')" = 0 ]; then echo "Radarr runs as root" >&2; exit 1; fi
if [ "$setuid_count" != 0 ]; then echo "image contains setuid/setgid files" >&2; exit 1; fi
