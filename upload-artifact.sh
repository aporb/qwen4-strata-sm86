#!/usr/bin/env bash
# upload-artifact.sh - publish the prebuilt Strata q4_lite sm_86 tree as a GitHub Release asset.
#
# Run this on the box that has the finished build, with GH_TOKEN in the environment:
#
#   GH_TOKEN=... ./upload-artifact.sh /workspace/strata
#
# The source directory must be named "strata" and contain:
#   build-q4lite/strata, build-vision/bin/strata-vision, terminal/serve/server.py,
#   a working .venv (or terminal/.venv), and LICENSE.
#
# It creates release v1 if it does not exist and uploads with --clobber, so rerunning
# refreshes the asset. No secret is read from disk or written to the archive.
#
# Environment (with defaults):
#   GH_TOKEN          required unless DRY_RUN=1 (classic: repo; fine-grained: Contents RW)
#   ARTIFACT_REPO     aporb/qwen4-strata-sm86
#   RELEASE_TAG       v1
#   ARTIFACT_ASSET    qwen4-strata-sm86-cuda128.tar.gz
#   OUT               $PWD/qwen4-strata-sm86-cuda128.tar.gz
#   DRY_RUN=1         build and verify the tarball, print size/sha256, do not touch GitHub
#   SKIP_UPLOAD=1     same as DRY_RUN but keeps OUT and exits without GitHub
#   ALLOW_NONWORKSPACE=1  permit a source path other than /workspace/strata (venv will not
#                         relocate; the released tree is expected at /workspace/strata)
#
# GitHub allows 2 GiB per release asset; the script refuses to publish a larger archive.

set -Eeuo pipefail

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-1}"
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
note() { printf '%s\n' "$*" >&2; }

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then usage 0; fi
[ "$#" -ge 1 ] || usage 1

ROOT=${1%/}
REPO=${ARTIFACT_REPO:-aporb/qwen4-strata-sm86}
TAG=${RELEASE_TAG:-v1}
ASSET=${ARTIFACT_ASSET:-qwen4-strata-sm86-cuda128.tar.gz}
OUT=${OUT:-$(dirname "$ROOT")/$ASSET}
DRY_RUN=${DRY_RUN:-0}
SKIP_UPLOAD=${SKIP_UPLOAD:-0}
if [ "$SKIP_UPLOAD" = "1" ]; then DRY_RUN=1; fi

case "$ROOT" in
  /*) ;;
  *) ROOT=$PWD/$ROOT ;;
esac
ROOT=${ROOT%/}
BASE=$(basename "$ROOT")

[ -d "$ROOT" ] || die "not a directory: $ROOT"
[ "$BASE" = "strata" ] || die "the build tree must be named 'strata' (got '$BASE'); the venv paths depend on /workspace/strata"
if [ "${ALLOW_NONWORKSPACE:-0}" != "1" ] && [ "$ROOT" != "/workspace/strata" ]; then
  die "expected /workspace/strata (or set ALLOW_NONWORKSPACE=1). The shipped venv is built for that absolute path."
fi

for rel in build-q4lite/strata build-vision/bin/strata-vision terminal/serve/server.py LICENSE; do
  [ -e "$ROOT/$rel" ] || die "missing required path: $ROOT/$rel"
done
[ -x "$ROOT/build-q4lite/strata" ] || die "engine not executable: $ROOT/build-q4lite/strata"
[ -x "$ROOT/build-vision/bin/strata-vision" ] || die "vision reader not executable: $ROOT/build-vision/bin/strata-vision"

VENV_REL=""
VP=""
for rel in .venv terminal/.venv; do
  cand=$ROOT/$rel/bin/python
  if [ -x "$cand" ] && "$cand" -c 'import numpy, jinja2, regex, yaml, tqdm, requests, PIL, psutil' 2>/dev/null; then
    VENV_REL=$rel
    VP=$cand
    break
  fi
done
[ -n "$VENV_REL" ] || die "no usable .venv or terminal/.venv under $ROOT (needs numpy jinja2 regex pyyaml tqdm requests pillow psutil)"

# The binaries must start; --version touches no GPU.
"$ROOT/build-q4lite/strata" --version >/dev/null 2>&1 || die "build-q4lite/strata --version failed"
"$ROOT/build-vision/bin/strata-vision" --version >/dev/null 2>&1 || die "strata-vision --version failed"

case "$OUT" in
  "$ROOT"/*) die "OUT must not be inside the source tree: $OUT" ;;
esac
mkdir -p "$(dirname "$OUT")"

INCLUDES=("$BASE/build-q4lite" "$BASE/build-vision" "$BASE/terminal" "$BASE/LICENSE")
if [ "$VENV_REL" = ".venv" ]; then INCLUDES+=("$BASE/.venv"); fi
if [ -d "$ROOT/engine/data" ]; then
  INCLUDES+=("$BASE/engine/data")
else
  note "note: $ROOT/engine/data is absent; the tarball has no engine/data entry"
fi

COMMIT=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)
CUDA_VER=$( { nvcc --version 2>/dev/null || true; } | sed -n 's/.*release \([0-9][0-9.]*\).*/\1/p' | head -1 )
[ -n "$CUDA_VER" ] || CUDA_VER=unknown
BUILT_UTC=$(date -u +%FT%TZ)

note "source:   $ROOT"
note "commit:   $COMMIT"
note "cuda:     $CUDA_VER"
note "venv:     $VENV_REL"
note "archive:  $OUT"

note "creating archive ..."
rm -f "$OUT"
tar -C "$(dirname "$ROOT")" -czf "$OUT" \
  --exclude='._*' --exclude='__pycache__' --exclude='*/__pycache__' --exclude='*/__pycache__/*' --exclude='*.pyc' \
  --exclude='*.log' --exclude='*.gguf' --exclude='*.safetensors' --exclude='*.ninfer' \
  --exclude='*/CMakeFiles' --exclude='*/CMakeFiles/*' \
  --exclude='*.o' --exclude='*.obj' --exclude='*.a' --exclude='*.lib' \
  --exclude='.ninja_deps' --exclude='.ninja_log' \
  --exclude='CMakeCache.txt' --exclude='cmake_install.cmake' \
  --exclude="$BASE/models" --exclude="$BASE/models/*" \
  --exclude="$BASE/terminal/models" --exclude="$BASE/terminal/models/*" \
  --exclude="$BASE/packs" --exclude="$BASE/packs/*" \
  --exclude="$BASE/terminal/packs" --exclude="$BASE/terminal/packs/*" \
  --exclude="$BASE/mtp" --exclude="$BASE/mtp/*" \
  --exclude="$BASE/terminal/mtp" --exclude="$BASE/terminal/mtp/*" \
  --exclude="$BASE/strata-*.json" --exclude="$BASE/terminal/strata-*.json" \
  --exclude="$BASE/run-*.sh" --exclude="$BASE/terminal/run-*.sh" \
  --exclude='.env' --exclude='.env.*' --exclude='*api_key*' --exclude='*.key' \
  --exclude='*.pem' --exclude='*.p12' \
  "${INCLUDES[@]}"

tar -tzf "$OUT" >/dev/null 2>&1 || die "archive failed to verify: $OUT"
SIZE=$(wc -c <"$OUT" | tr -d ' ')
[ "$SIZE" -gt 10485760 ] || die "archive is only $SIZE bytes; expected a multi-megabyte build"
if [ "$SIZE" -gt 2000000000 ]; then
  rm -f "$OUT"
  die "archive is $SIZE bytes; GitHub rejects assets over 2,000,000,000 bytes. Prune build tests/logs or split the asset."
fi

if command -v sha256sum >/dev/null 2>&1; then
  SHA=$(sha256sum "$OUT" | awk '{print $1}')
else
  SHA=$(shasum -a 256 "$OUT" | awk '{print $1}')
fi
SIZE_MIB=$(awk -v b="$SIZE" 'BEGIN{printf "%.1f", b/1048576}')

note "size:     $SIZE_MIB MiB"
note "sha256:   $SHA"

if [ "$DRY_RUN" = "1" ]; then
  note "DRY_RUN/SKIP_UPLOAD set; not contacting GitHub"
  printf '%s\n' "$OUT"
  exit 0
fi

[ -n "${GH_TOKEN:-}" ] || die "GH_TOKEN is not set (classic scope: repo; fine-grained: Contents Read and write)"
export GH_TOKEN
command -v gh >/dev/null 2>&1 || die "gh CLI is not installed"

NOTES=$(cat <<EOF
Prebuilt Strata q4_lite engine + Terminal for Qwen4-35B-A3B on NVIDIA sm_86 (RTX A6000 / RTX 3090).

- Source: https://github.com/aporb/Strata tree qwen4-35b-a3b at $COMMIT
- Upstream change: https://github.com/Niko1221/Strata/pull/7774 (qwen4exp q4_lite support)
- Build: Ubuntu 24.04, CUDA $CUDA_VER, CMake/Ninja, Release
  -DSTRATA_ENABLE_CUDA=ON -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_GEOMETRY=q4_lite
  -DCMAKE_CUDA_ARCHITECTURES=86 -DSTRATA_BUILD_TESTS=OFF
- Vision reader: build-vision/bin/strata-vision, portable CPU build
- Archive root: strata/ (extract in /workspace)
- Built: $BUILT_UTC
- SHA-256: $SHA

No model weights, packs, run configs or credentials are included. MIT; see LICENSE inside.
Consume with onstart-fast.sh from the same repository.
EOF
)

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  note "release $TAG exists; uploading with --clobber"
else
  note "creating release $TAG on $REPO"
  gh release create "$TAG" --repo "$REPO" \
    --title "Strata q4_lite sm_86 build (Qwen4-35B-A3B, CUDA $CUDA_VER)" \
    --notes "$NOTES"
fi

note "uploading $ASSET ..."
gh release upload "$TAG" "$OUT" --repo "$REPO" --clobber

note "published: https://github.com/$REPO/releases/download/$TAG/$ASSET"
printf '%s  %s\n' "$SHA" "$ASSET"
