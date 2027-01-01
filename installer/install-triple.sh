#!/usr/bin/env bash
# install-triple.sh - Track-A triple-boot wrapper for the SharkyWoA-sheng installer.
#
# Windows 11 + HyperOS + macOS (UniXNU) on Xiaomi Pad 6S Pro 12.4 (sheng).
# The unified 33-partition / 64-entry GPT is written SEPARATELY with
# `fastboot flash partition:0 triple-gpt-both0.bin`; this wrapper only runs the
# Windows installer against that existing layout, with --repartition no.
#
# NOTE: install.sh runs from the extracted RELEASE package (it needs dist/),
# not from this git clone. Copy this file and the patched restore_android.py
# into the release dir before use, or pass --release-dir explicitly.
set -euo pipefail

INSTALLER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$INSTALLER_DIR")"
WS_ROOT="$(dirname "$REPO_ROOT")"

DEPS_BIN="${WOA_DEPS_BIN:-$WS_ROOT/tools/local-brew/bin}"
FASTBOOT="${WOA_FASTBOOT:-$WS_ROOT/tools/platform-tools/fastboot}"
RELEASE_DIR="${WOA_RELEASE_DIR:-}"
ISO="${WOA_WIN11_ISO:-}"
DOWNLOAD_ISO=0
DRY_RUN=0
CHECK_ONLY=0

usage() {
  cat <<'EOF'
Usage: ./install-triple.sh [options]
  --release-dir <dir>   Extracted SharkyWoA-sheng release package (contains dist/ and installer/)
  --iso <win11.iso>     Local Windows 11 ARM64 ISO
  --download-iso        Download official en-US Windows 11 ARM64 ISO from Microsoft CDN
  --check-only          Read-only: verify the tablet already carries the unified GPT, then exit
  --dry-run             Generate/verify payload only, do not touch the tablet
Env: WOA_DEPS_BIN, WOA_FASTBOOT, WOA_RELEASE_DIR, WOA_WIN11_ISO
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release-dir) RELEASE_DIR="${2:-}"; [[ -n "$RELEASE_DIR" ]] || { echo "[ERROR] --release-dir needs a value"; exit 1; }; shift 2 ;;
    --iso) ISO="${2:-}"; [[ -n "$ISO" ]] || { echo "[ERROR] --iso needs a value"; exit 1; }; shift 2 ;;
    --download-iso) DOWNLOAD_ISO=1; shift ;;
    --check-only) CHECK_ONLY=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[ERROR] Unknown option: $1"; usage; exit 1 ;;
  esac
done

# Auto-detect release dir: prefer the extracted release package in ../firmware.
if [[ -z "$RELEASE_DIR" && -d "$WS_ROOT/firmware/SharkyWoA-sheng" ]]; then
  RELEASE_DIR="$WS_ROOT/firmware/SharkyWoA-sheng"
fi
[[ -n "$RELEASE_DIR" ]] || { echo "[ERROR] No release dir; pass --release-dir or set WOA_RELEASE_DIR"; exit 1; }
[[ -d "$RELEASE_DIR" ]] || { echo "[ERROR] Release dir not found: $RELEASE_DIR"; exit 1; }

echo "[CHECK] Host tools"
export PATH="$DEPS_BIN:$PATH"
for tool in wimlib-imagex mcopy mkfs.fat; do
  command -v "$tool" >/dev/null 2>&1 || { echo "[ERROR] Missing $tool; run tools/setup_woa_deps.sh"; exit 1; }
done
[[ -x "$FASTBOOT" ]] || { echo "[ERROR] fastboot not found at $FASTBOOT"; exit 1; }

echo "[CHECK] Patched installer (Track-A unixnu allow-list)"
RA="$RELEASE_DIR/installer/restore_android.py"
[[ -f "$RA" ]] || { echo "[ERROR] Missing $RA"; exit 1; }
grep -q 'TRIPLE_PART_NAMES' "$RA" || {
  echo "[ERROR] Release package still has the STOCK restore_android.py."
  echo "        It will reject the 128 GiB 'unixnu' partition with:"
  echo "        'Detected unrecognized large partition ... in getvar all!'"
  echo "        Overlay installer/restore_android.py from the qwejay-tripleboot-trackA branch first."
  exit 1
}
[[ -f "$RELEASE_DIR/installer/install.sh" && -f "$RELEASE_DIR/dist/UEFI-sheng.img" ]] || {
  echo "[ERROR] Incomplete release package (need installer/install.sh and dist/UEFI-sheng.img)"; exit 1
}

echo "[CHECK] Device reports unified 33-partition GPT (read-only)"
# fastboot waits forever for a device when none is attached; bound it to 15s.
GETVAR_ALL="$(python3 - "$FASTBOOT" <<'PY'
import subprocess, sys

def s(x):
    if x is None:
        return ""
    return x if isinstance(x, str) else x.decode(errors="replace")

try:
    p = subprocess.run([sys.argv[1], "getvar", "all"], capture_output=True, text=True, timeout=15)
    sys.stdout.write(s(p.stdout) + "\n" + s(p.stderr))
except subprocess.TimeoutExpired as e:
    sys.stdout.write(s(e.stdout) + "\n" + s(e.stderr))
PY
)"
if ! printf '%s' "$GETVAR_ALL" | grep -q 'partition-size:unixnu:'; then
  echo "[ERROR] 'unixnu' missing from 'fastboot getvar all'."
  echo "        Flash the unified GPT first, then reboot bootloader and re-check."
  echo "        If ABL rejects npe=64, restore the backed-up stock gpt_both0.bin."
  exit 1
fi
for p in userdata winesp winstage win11 unixnu; do
  printf '%s' "$GETVAR_ALL" | grep -q "partition-size:$p:" || {
    echo "[ERROR] Missing partition '$p' in getvar all"; exit 1
  }
done
echo "[OK] Unified GPT detected (userdata/winesp/winstage/win11/unixnu present)."

if [[ "$CHECK_ONLY" == "1" ]]; then
  echo "[OK] --check-only: no writes performed."
  exit 0
fi

if [[ "$DOWNLOAD_ISO" == "0" ]]; then
  if [[ -z "$ISO" ]]; then
    for cand in "$WS_ROOT/firmware/Win11_ARM64_en-US.iso" "$WS_ROOT/firmware/"*.iso; do
      [[ -f "$cand" ]] && { ISO="$cand"; break; }
    done
  fi
  [[ -n "$ISO" && -f "$ISO" ]] || { echo "[ERROR] No Windows 11 ARM64 ISO; pass --iso or --download-iso"; exit 1; }
fi

ARGS=(
  --release-dir "$RELEASE_DIR"
  --action install
  --mode dual
  --ram 12
  --win-gb 128
  --repartition no
  --flash-uefi dualboot
  --non-interactive
)
[[ "$DOWNLOAD_ISO" == "1" ]] && ARGS+=(--download-iso) || ARGS+=(--iso "$ISO")
[[ "$DRY_RUN" == "1" ]] && ARGS+=(--dry-run)

echo ""
echo "[RUN] install.sh ${ARGS[*]}"
echo "      boot_<slot> will be patched in-place with Sharky Boot Menu;"
echo "      macOS stays a temporary 'fastboot boot boot-dualboot-12gb.img' entry."
exec bash "$RELEASE_DIR/installer/install.sh" "${ARGS[@]}"
