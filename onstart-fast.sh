#!/usr/bin/env bash
# onstart-fast.sh - Vast.ai provisioning for a prebuilt Strata q4_lite sm_86 tree.
#
# Installs the few packages needed, downloads the release tarball when it exists, verifies
# the engine and vision binaries and the Python venv, and falls back to building the pinned
# commit when the release is absent or unusable. It does NOT download model weights, write
# run configs, create API keys or start the server; the caller template adds those.
#
#   bash /workspace/onstart-fast.sh [/workspace/strata]
#
# Environment:
#   STRATA_ROOT       /workspace/strata       install path ($1 wins)
#   ARTIFACT_REPO     aporb/qwen4-strata-sm86 release repo
#   RELEASE_TAG       v1
#   ARTIFACT_ASSET    qwen4-strata-sm86-cuda128.tar.gz
#   STRATA_COMMIT     ac85058c...             source-fallback commit
#   SOURCE_REPO       https://github.com/aporb/Strata.git
#   SOURCE_BRANCH     qwen4-35b-a3b
#   CUDA_ARCH         86                      source-fallback -DCMAKE_CUDA_ARCHITECTURES
#   JOBS              nproc                   source-fallback build parallelism (capped at 32)
#   STRATA_SKIP_APT   0                       set 1 when the image already has the toolchain
#   SKIP_RELEASE      0                       skip the download and always build from source
#   FORCE_REBUILD     0                       ignore an installed tree and rebuild/download
#
# Outputs (same format as the other qwen4 onstart scripts):
#   /workspace/timeline.txt        "phase                    +Ns onstart  +Ns boot  HH:MM:SSZ"
#   /workspace/strata-build.ready  build phase complete
#   /workspace/READY               kind=strata-build (written only when absent)
#   /workspace/onstart-fast.log    full log

set -Eeuo pipefail

WS=${WS:-/workspace}
ROOT=${1:-${STRATA_ROOT:-$WS/strata}}
ROOT=${ROOT%/}
REPO=${ARTIFACT_REPO:-aporb/qwen4-strata-sm86}
TAG=${RELEASE_TAG:-v1}
ASSET=${ARTIFACT_ASSET:-qwen4-strata-sm86-cuda128.tar.gz}
SRC_REPO=${SOURCE_REPO:-https://github.com/aporb/Strata.git}
SRC_BRANCH=${SOURCE_BRANCH:-qwen4-35b-a3b}
SRC_COMMIT=${STRATA_COMMIT:-ac85058cad203cbd5aa2ea726fe2156a162eb0ef}
CUDA_ARCH=${CUDA_ARCH:-86}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 8)}
if [ "$JOBS" -gt 32 ]; then JOBS=32; fi

TIMELINE=$WS/timeline.txt
READY=$WS/READY
BUILD_READY=$WS/strata-build.ready
LOG=$WS/onstart-fast.log
TARBALL=$WS/$ASSET
BASE=$(basename "$ROOT")

die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
trap 'rc=$?; printf "ERROR: onstart-fast.sh line %s exited %s\n" "$LINENO" "$rc" >&2' ERR

mkdir -p "$WS"
touch "$TIMELINE"
exec > >(tee -a "$LOG") 2>&1

T0=$(date +%s)
BOOT_EPOCH=$(awk '$1=="btime"{print $2}' /proc/stat 2>/dev/null || true)
[ -n "${BOOT_EPOCH:-}" ] || BOOT_EPOCH=$T0
phase() {
  local now hook boot
  now=$(date +%s)
  hook=$((now - T0))
  boot=$((now - BOOT_EPOCH))
  printf '%-22s +%5ds onstart  +%5ds boot  %s\n' \
    "$1" "$hook" "$boot" "$(date -u +%H:%M:%SZ)" | tee -a "$TIMELINE"
}
rm -f "$BUILD_READY"
printf '\n# %s  strata q4_lite sm_86 build-only (onstart-fast)\n' "$(date -u +%FT%TZ)" >> "$TIMELINE"
phase "boot"

[ "$BASE" = "strata" ] || die "install path must end in /strata (got $ROOT); the release venv assumes /workspace/strata"

# --- 1. packages -----------------------------------------------------------
python_has_venv() { python3 -c 'import venv, ensurepip' >/dev/null 2>&1; }
need_apt=0
for c in git cmake ninja curl python3 cc c++; do
  command -v "$c" >/dev/null 2>&1 || need_apt=1
done
python_has_venv || need_apt=1
if [ "$need_apt" = 1 ]; then
  [ "${STRATA_SKIP_APT:-0}" = 1 ] && die "missing build/runtime packages and STRATA_SKIP_APT=1"
  phase "apt install"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  apt-get install -y --no-install-recommends \
    build-essential cmake ninja-build git curl ca-certificates \
    python3 python3-venv python3-pip pkg-config
fi
for c in git cmake ninja curl python3; do
  command -v "$c" >/dev/null 2>&1 || die "required command not found after apt: $c"
done
cmake_ver=$(cmake --version | awk 'NR==1{print $3}')
if [ "$(printf '%s\n3.24\n' "$cmake_ver" | sort -V | head -1)" != "3.24" ]; then
  die "CMake $cmake_ver is too old; the engine needs >= 3.24 (use an Ubuntu 24.04 image)"
fi
phase "deps ready"

# --- 2. GPU sanity (do not fail: the driver may still be initialising) -----
CAP=""
if command -v nvidia-smi >/dev/null 2>&1; then
  CAP=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d ' ' || true)
  if [ -n "$CAP" ] && [ "$CAP" != "8.6" ] && [ "$CUDA_ARCH" = "86" ]; then
    printf 'WARNING: GPU compute capability %s is not 8.6; the release asset is sm_86 only. Set CUDA_ARCH to rebuild.\n' "$CAP"
  fi
fi
phase "gpu ${CAP:-unknown}"

# --- helpers ---------------------------------------------------------------
bin_ok() {
  [ -x "$1" ] || return 1
  "$1" --version >/dev/null 2>&1 || return 1
  if command -v ldd >/dev/null 2>&1 && ldd "$1" 2>&1 | grep -q 'not found'; then
    return 1
  fi
  return 0
}
verify_tree() {
  [ -d "$1" ] || return 1
  bin_ok "$1/build-q4lite/strata" || return 1
  bin_ok "$1/build-vision/bin/strata-vision" || return 1
  [ -f "$1/terminal/serve/server.py" ] || return 1
  return 0
}
venv_ok() {
  [ -x "$1" ] && "$1" -c 'import numpy, jinja2, regex, yaml, tqdm, requests, PIL, psutil' >/dev/null 2>&1
}
find_python() {
  local p
  for p in "$ROOT/.venv/bin/python" "$ROOT/terminal/.venv/bin/python"; do
    if venv_ok "$p"; then printf '%s\n' "$p"; return 0; fi
  done
  return 1
}
make_venv() {
  phase "venv create"
  rm -rf "$ROOT/.venv"
  python3 -m venv "$ROOT/.venv" || die "python3 -m venv failed (install python3-venv)"
  "$ROOT/.venv/bin/python" -m pip install --quiet --upgrade pip wheel
  "$ROOT/.venv/bin/python" -m pip install --quiet -r "$ROOT/terminal/requirements.txt"
}
ensure_venv() {
  if ! PY=$(find_python); then
    make_venv
    PY=$ROOT/.venv/bin/python
    venv_ok "$PY" || die "new venv cannot import the runtime packages"
  fi
  phase "venv ready"
}

# --- 3. fast path: release asset ------------------------------------------
MODE=""
try_release() {
  if [ "${SKIP_RELEASE:-0}" = "1" ]; then
    phase "release skipped (SKIP_RELEASE=1)"
    return 1
  fi
  local url="https://github.com/$REPO/releases/download/$TAG/$ASSET"
  local code stage cand
  phase "release probe"
  code=$(curl -sSIL --connect-timeout 15 --max-time 60 -o /dev/null -w '%{http_code}' "$url" 2>/dev/null) || code=000
  if [ "$code" != "200" ]; then
    phase "release absent (HTTP $code)"
    return 1
  fi

  avail_kb=$(df -Pk "$WS" | awk 'NR==2{print $4}')
  if [ -n "$avail_kb" ] && [ "$avail_kb" -lt 4000000 ]; then
    printf 'WARNING: only %s MiB free under %s; the download needs roughly 2-4 GiB of headroom\n' "$((avail_kb/1024))" "$WS"
  fi

  phase "release download"
  rm -f "$TARBALL"
  if ! curl -fL --connect-timeout 20 --retry 5 --retry-delay 5 --retry-all-errors \
      -o "$TARBALL" "$url"; then
    rm -f "$TARBALL"
    printf 'WARNING: release download failed; falling back to a source build\n'
    return 1
  fi
  if ! tar -tzf "$TARBALL" >/dev/null 2>&1; then
    rm -f "$TARBALL"
    printf 'WARNING: downloaded archive failed gzip/tar verification; falling back\n'
    return 1
  fi
  phase "release downloaded"

  stage=$WS/.strata-stage.$$
  rm -rf "$stage"
  mkdir -p "$stage"
  if ! tar -xzf "$TARBALL" -C "$stage"; then
    rm -rf "$stage" "$TARBALL"
    printf 'WARNING: archive extraction failed; falling back\n'
    return 1
  fi
  cand=$stage/strata
  [ -d "$cand" ] || cand=$stage/$BASE
  if ! verify_tree "$cand"; then
    phase "release tree failed verification"
    rm -rf "$stage" "$TARBALL"
    return 1
  fi

  rm -rf "$ROOT"
  mv "$cand" "$ROOT"
  rm -rf "$stage" "$TARBALL"
  MODE=release
  phase "release extracted"
  return 0
}

# --- 4. fallback: build the pinned commit ---------------------------------
build_source() {
  phase "source checkout"
  if [ -d "$ROOT/.git" ]; then
    if ! git -C "$ROOT" cat-file -e "$SRC_COMMIT^{commit}" 2>/dev/null; then
      git -C "$ROOT" fetch --depth 1 origin "$SRC_COMMIT" \
        || git -C "$ROOT" fetch --depth 1 origin "$SRC_BRANCH"
    fi
    git -C "$ROOT" checkout -q -f "$SRC_COMMIT"
  else
    rm -rf "$ROOT"
    git clone --depth 1 --branch "$SRC_BRANCH" "$SRC_REPO" "$ROOT"
    if ! git -C "$ROOT" cat-file -e "$SRC_COMMIT^{commit}" 2>/dev/null; then
      git -C "$ROOT" fetch --depth 1 origin "$SRC_COMMIT"
    fi
    git -C "$ROOT" checkout -q -f "$SRC_COMMIT"
  fi
  phase "checkout ${SRC_COMMIT:0:8}"

  command -v nvcc >/dev/null 2>&1 || die "nvcc not found; the source fallback needs the CUDA toolkit"
  cmake -S "$ROOT/engine" -B "$ROOT/build-q4lite" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DSTRATA_ENABLE_CUDA=ON \
    -DSTRATA_NATIVE_EXPERTS=ON \
    -DSTRATA_BUILD_TESTS=OFF \
    -DSTRATA_GEOMETRY=q4_lite \
    -DCMAKE_CUDA_ARCHITECTURES="$CUDA_ARCH"
  cmake --build "$ROOT/build-q4lite" --target strata -j "$JOBS"
  phase "engine built"

  cmake -S "$ROOT/terminal/tools/vision" -B "$ROOT/build-vision" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release
  cmake --build "$ROOT/build-vision" --target strata-vision -j "$JOBS"
  phase "vision built"

  MODE=source
}

# --- 5. install ------------------------------------------------------------
if [ "${FORCE_REBUILD:-0}" != "1" ] && verify_tree "$ROOT"; then
  MODE=existing
  phase "artifact already installed"
  ensure_venv
else
  if ! try_release; then
    build_source
  fi
  ensure_venv
fi

[ -n "${MODE:-}" ] || die "internal: install mode not set"
verify_tree "$ROOT" || die "engine/vision verification failed after install"
venv_ok "$PY" || die "venv verification failed after install"

# --- 6. record + markers (same format as the other qwen4 onstart scripts) --
CUDA_VER=$( { nvcc --version 2>/dev/null || true; } | sed -n 's/.*release \([0-9][0-9.]*\).*/\1/p' | head -1 )
[ -n "$CUDA_VER" ] || CUDA_VER=unknown
ELAPSED=$(( $(date +%s) - T0 ))
printf '{\n  "mode": "%s",\n  "root": "%s",\n  "commit": "%s",\n  "cuda_arch": "%s",\n  "cuda_toolkit": "%s",\n  "python": "%s",\n  "elapsed_s": %s,\n  "built_utc": "%s"\n}\n' \
  "$MODE" "$ROOT" "$SRC_COMMIT" "$CUDA_ARCH" "$CUDA_VER" "$PY" "$ELAPSED" "$(date -u +%FT%TZ)" \
  > "$ROOT/.artifact.json"

printf 'mode=%s\nroot=%s\ncommit=%s\nengine=%s\nvision=%s\npython=%s\nelapsed_s=%s\n' \
  "$MODE" "$ROOT" "$SRC_COMMIT" "$ROOT/build-q4lite/strata" \
  "$ROOT/build-vision/bin/strata-vision" "$PY" "$ELAPSED" > "$BUILD_READY"

if [ ! -e "$READY" ]; then
  printf 'ready_utc=%s\nkind=strata-build\nmode=%s\nroot=%s\ncommit=%s\nengine=%s\nvision=%s\npython=%s\n' \
    "$(date -u +%FT%TZ)" "$MODE" "$ROOT" "$SRC_COMMIT" \
    "$ROOT/build-q4lite/strata" "$ROOT/build-vision/bin/strata-vision" "$PY" > "$READY"
else
  printf 'note: %s already exists (caller-owned); not overwriting\n' "$READY"
fi

phase "READY (build artifacts)"
printf 'Strata q4_lite sm_86 build ready: mode=%s root=%s elapsed=%ss\n' "$MODE" "$ROOT" "$ELAPSED"
