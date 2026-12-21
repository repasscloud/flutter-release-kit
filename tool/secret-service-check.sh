#!/usr/bin/env bash
# Checks frk's secret-service: backend against a real Secret Service
# (gnome-keyring and libsecret's secret-tool) in a Linux container, without a
# desktop. Needs Docker. Uses only throwaway test values.
#
#   tool/secret-service-check.sh
#
# Builds frk from the committed HEAD, then checks: doctor's report; set,
# exists and delete; the stored attributes and label; that an item saved the
# old way (no application=frk) is read and replaced on update; that a locked
# keyring is reported as locked, not as a missing secret; and that a session
# with no Secret Service says so. What it can't cover is a desktop's unlock
# prompt and Seahorse: see "Checking it on a real desktop" in
# doc/setup/linux.md.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
command -v docker >/dev/null || { echo "error: docker is not on PATH." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "error: the Docker daemon is not running." >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$root" archive HEAD | tar -x -C "$work"
cat > "$work/Dockerfile.frk-ss" <<'DOCKERFILE'
FROM dart:stable
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      gnome-keyring libsecret-tools dbus dbus-x11 git >/dev/null && rm -rf /var/lib/apt/lists/*
COPY . /src
WORKDIR /src
RUN dart pub get >/dev/null && dart compile exe bin/frk.dart -o /usr/local/bin/frk >/dev/null
RUN mkdir /app && cd /app && git init -q \
 && printf 'app: demo\ntargets: [web]\n' > release.yaml && printf 'name: demo\nversion: 1.0.0+1\n' > pubspec.yaml
CMD ["dbus-run-session", "--", "bash", "/src/tool/linux/secret-service-check-inner.sh"]
DOCKERFILE

echo "Building frk in a Linux container (first run downloads the Dart image)..."
docker build -q -f "$work/Dockerfile.frk-ss" -t frk-secret-service-check "$work" >/dev/null
# dbus-run-session's and gcr-prompter's own noise is filtered out.
docker run --rm frk-secret-service-check 2>&1 \
  | grep -v -e 'ignoring unknown child process' -e '^dbus-daemon\[' -e 'Gtk-WARNING' -e '^$'
