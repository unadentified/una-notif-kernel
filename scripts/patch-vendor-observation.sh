#!/bin/bash
#
# patch-vendor-observation.sh -- make aci_gap_start_observation_proc linkable.
#
# The vendor archive exports the ACI 0xFCA2 entry point as a LOCAL symbol:
#
#   $ arm-none-eabi-nm libuna_vendor.a | grep observation
#   00000001 t aci_gap_start_observation_proc
#
# so nothing outside st_ble.o can call it. This script copies the archive to a
# BUILD-LOCAL path, extracts st_ble.o, globalizes ONLY that one symbol, and
# re-archives. Nothing under Software/ThirdParty/ is written; the result must
# never be committed (ST licence SLA0055) -- /build-probe/ is gitignored.
#
# Usage:
#   scripts/patch-vendor-observation.sh [output-dir]
#
# Default output dir: build-probe/vendor/libuna_vendor.a
#
# Needs the ARM binutils that ship inside the CubeIDE image
# (xanderhendriks/stm32cubeide:16.0). If they are not on PATH the script
# re-runs itself in that container, so it works straight from the host.
#
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SRC="$ROOT/Software/ThirdParty/VendorLib/lib/libuna_vendor.a"
OUTDIR="${1:-$ROOT/build-probe/vendor}"
OUT="$OUTDIR/libuna_vendor.a"

SYMBOL=aci_gap_start_observation_proc
MEMBER=st_ble.o

log() { printf '%s\n' "$*" >&2; }
die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

need_tools() {
    command -v arm-none-eabi-objcopy >/dev/null 2>&1 &&
    command -v arm-none-eabi-ar      >/dev/null 2>&1 &&
    command -v arm-none-eabi-nm      >/dev/null 2>&1
}

# --- run inside the CubeIDE image when the host has no ARM binutils ---------
if ! need_tools; then
    if [ "${UNA_PROBE_IN_CONTAINER:-0}" = "1" ]; then
        die "ARM binutils still not on PATH inside the container"
    fi
    command -v docker >/dev/null 2>&1 || die \
        "host has no arm-none-eabi-* tools and no docker to run them in"

    case "$OUTDIR" in
        "$ROOT"*) C_OUT="/workspace${OUTDIR#"$ROOT"}" ;;
        *) die "output dir must live inside the repository ($ROOT): $OUTDIR" ;;
    esac

    log "host has no ARM binutils; re-running inside xanderhendriks/stm32cubeide:16.0"
    exec docker run --rm \
        -u "$(id -u):$(id -g)" -e HOME=/tmp -e UNA_PROBE_IN_CONTAINER=1 \
        -v "$ROOT:/workspace" -w /workspace \
        xanderhendriks/stm32cubeide:16.0 bash -c '
            tc=$(dirname "$(find /opt/st/stm32cubeide_* \
                 -name arm-none-eabi-objcopy -type f | head -n 1)")
            export PATH="$tc:$PATH"
            exec /workspace/scripts/patch-vendor-observation.sh "$1"
        ' bash "$C_OUT"
fi

[ -f "$SRC" ] || die "vendor archive not found: $SRC"

# --- proof BEFORE, straight from the pristine archive ----------------------
before=$(arm-none-eabi-nm "$SRC" | grep -E "[[:space:]]$SYMBOL\$" || true)
[ -n "$before" ] || die "$SYMBOL is not defined in $SRC -- vendor library changed?"

before_binding=$(printf '%s\n' "$before" | awk '{print $2}')
if [ "$before_binding" != "t" ]; then
    log "note: symbol is already '$before_binding' (not 't'); nothing to globalize"
fi

mkdir -p "$OUTDIR"
WORK=$(mktemp -d "$OUTDIR/.work.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# --- rebuild the archive from a COPY, leaving the source tree untouched ----
(
    cd "$WORK"
    arm-none-eabi-ar x "$SRC" "$MEMBER" \
        || die "could not extract $MEMBER from $SRC"

    arm-none-eabi-objcopy --globalize-symbol="$SYMBOL" "$MEMBER" "$MEMBER.new" \
        || die "objcopy failed to globalize $SYMBOL"
    mv -f "$MEMBER.new" "$MEMBER"

    cp "$SRC" libuna_vendor.a
    arm-none-eabi-ar d  libuna_vendor.a "$MEMBER" >/dev/null
    # -D: deterministic archive (no timestamps/uid), so re-running this script
    # on the same input produces the same bytes -- idempotent, provably.
    arm-none-eabi-ar rcsD libuna_vendor.a "$MEMBER" \
        || die "could not re-archive $MEMBER"
)

mv -f "$WORK/libuna_vendor.a" "$OUT"

# --- proof AFTER, from the patched archive --------------------------------
after=$(arm-none-eabi-nm "$OUT" | grep -E "[[:space:]]$SYMBOL\$" || true)
after_binding=$(printf '%s\n' "$after" | awk '{print $2}')

[ "$after_binding" = "T" ] || die \
    "symbol is still '$after_binding' in $OUT -- patch did not take"

# Every other symbol must be bit-identical, and no member may have been added
# or dropped. Compare the full nm listings without the per-member headers.
arm-none-eabi-nm "$SRC" | grep -v ':$' | sort > "$WORK/before.nm"
arm-none-eabi-nm "$OUT" | grep -v ':$' | sort > "$WORK/after.nm"
if ! diff -u "$WORK/before.nm" "$WORK/after.nm" > "$WORK/symbols.diff"; then
    changed=$(grep -c '^[+-][^+-]' "$WORK/symbols.diff" || true)
    if [ "$changed" -ne 2 ]; then
        log "symbol diff (expected only the one binding change):"
        cat "$WORK/symbols.diff" >&2
        die "patch changed $changed symbol lines; refusing to use this archive"
    fi
fi

members_before=$(arm-none-eabi-ar t "$SRC" | sort | tr '\n' ' ')
members_after=$(arm-none-eabi-ar t "$OUT" | sort | tr '\n' ' ')
[ "$members_before" = "$members_after" ] || die \
    "member list changed: [$members_before] -> [$members_after]"

{
    echo "vendor archive patched for the observation probe"
    echo "  source : $SRC"
    echo "           md5 $(md5sum "$SRC" | awk '{print $1}')"
    echo "  output : $OUT"
    echo "           md5 $(md5sum "$OUT" | awk '{print $1}')"
    echo "  members: $members_after"
    echo "  before : $before"
    echo "  after  : $after"
    echo "  only the binding of $SYMBOL changed; all other symbols identical"
    echo "  DO NOT COMMIT the output. ST licence SLA0055; /build-probe/ is gitignored."
} >&2

printf '%s\n' "$OUT"
