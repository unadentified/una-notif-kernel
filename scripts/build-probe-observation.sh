#!/bin/bash
#
# build-probe-observation.sh -- build the observation-probe image (flag ON).
#
# Produces a .ota that runs GAP observation (ACI 0xFCA2) when an app starts a
# beacon scan session. This is an EXPERIMENT: see PROBE-OBSERVATION.md. Do not
# ship it.
#
# What it does, in order:
#   1. makes a build-local patched libuna_vendor.a (symbol still LOCAL in the
#      vendor archive) via scripts/patch-vendor-observation.sh;
#   2. temporarily edits the CubeIDE project: -DBLE_OBSERVATION_PROBE=1 and the
#      vendor library search path pointed at the patched directory;
#   3. cleans the Debug-STM32U5A5 configuration so nothing is linked from an
#      object built without the flag, then runs the README Docker build;
#   4. copies the .ota/.gld/.hex into build-probe/artifacts/ and restores the
#      project file on the way out.
#
# The normal build is untouched: BLE_OBSERVATION_PROBE defaults to 0 and the
# project is restored even if this build fails.
#
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PROJ="$ROOT/Software/App/UnaWatch-CubeIDE"
LIBDIR_HOST="$ROOT/build-probe/vendor"
# Relative -L paths in the generated link line are resolved from the build
# directory (Software/App/UnaWatch-CubeIDE/Debug-STM32U5A5), not the project.
LIBDIR_PROJ="../../../../build-probe/vendor"
BACKUP="$ROOT/build-probe/cproject.probe-backup"
ART="$ROOT/build-probe/artifacts"
VERSION="${PROBE_BUILD_VERSION:-1.8.0-rc1-probeobservation}"

log() { printf '%s\n' "$*" >&2; }
die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "docker is required"

# --- 1. patched vendor archive (never touches Software/ThirdParty) ---------
"$ROOT/scripts/patch-vendor-observation.sh" "$LIBDIR_HOST" >/dev/null
[ -f "$LIBDIR_HOST/libuna_vendor.a" ] || die "patched archive missing"

# --- 2. project config, with a restore on every exit path ------------------
python3 "$ROOT/scripts/probe-cproject.py" apply \
    "$PROJ/.cproject" "$LIBDIR_PROJ" "$BACKUP"

cleanup() {
    python3 "$ROOT/scripts/probe-cproject.py" restore "$PROJ/.cproject" "$BACKUP" \
        >/dev/null 2>&1 || true
    # If the backup restore did not take (it failed once when a previous run
    # had already consumed it), fall back to git, which is authoritative for
    # this file: no probe edit may survive the build.
    if grep -q "BLE_OBSERVATION_PROBE=1" "$PROJ/.cproject" 2>/dev/null; then
        git -C "$ROOT" checkout -- Software/App/UnaWatch-CubeIDE/.cproject \
            >/dev/null 2>&1 || true
    fi
    if grep -q "BLE_OBSERVATION_PROBE=1" "$PROJ/.cproject" 2>/dev/null; then
        log "ERROR: .cproject still carries the probe define; restore it by hand"
    fi
    git -C "$ROOT" checkout -- \
        Software/App/UnaWatch-CubeIDE/.project \
        Software/App/UnaWatch-CubeIDE/.settings >/dev/null 2>&1 || true
}
trap cleanup EXIT

# --- 3./4. clean build in the release container ---------------------------
log "building probe image ($VERSION); artifacts land in build-probe/artifacts/"
docker run --rm -e BUILD_VERSION="$VERSION" -v "$ROOT:/workspace" \
    xanderhendriks/stm32cubeide:16.0 bash -c '
        set -e
        # No object built without -DBLE_OBSERVATION_PROBE=1 may be reused.
        rm -rf /workspace/Software/App/UnaWatch-CubeIDE/Debug-STM32U5A5
        # Package indexes in the image can be stale; a hash mismatch on one
        # index aborts the chain, so clear and retry rather than fail the build.
        for i in 1 2 3; do
            rm -rf /var/lib/apt/lists/*
            apt-get update && break
        done
        apt-get install -y git && \
        git config --global --add safe.directory /workspace && \
        . /workspace/SDK/Utilities/Scripts/build-cube/find-cube.sh && \
        . /workspace/SDK/Utilities/Scripts/build-cube/una-version.sh \
          /workspace/Software/App/UnaWatch-CubeIDE/ && \
        /workspace/SDK/Utilities/Scripts/build-cube/build-cube.sh \
          /workspace/Software/App/UnaWatch-CubeIDE/
    '

# --- 5. collect artifacts -------------------------------------------------
mkdir -p "$ART"
found=0
for ext in ota gld hex; do
    src="$ROOT/Exe/UnaWatch-Kernel_${VERSION}.${ext}"
    if [ -f "$src" ]; then
        cp -f "$src" "$ART/probe-${VERSION}.${ext}"
        found=$((found + 1))
    fi
done
[ "$found" -gt 0 ] || die "build reported success but no Exe/UnaWatch-Kernel_${VERSION}.* appeared"

log "probe artifacts:"
for ext in ota gld hex; do
    f="$ART/probe-${VERSION}.${ext}"
    [ -f "$f" ] && log "  $f  $(stat -c '%s bytes' "$f")"
done
