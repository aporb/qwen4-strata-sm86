# qwen4-strata-sm86

Prebuilt **Strata `q4_lite`** engine + Terminal for **Qwen4-35B-A3B** on NVIDIA **sm_86**
(RTX A6000 48 GB, RTX 3090 24 GB), built against **CUDA 12.8**.

The point is Vast.ai spin-up: a template downloads one tarball and extracts it instead of
compiling the engine and the vision reader on every rental. The consuming image must provide an
NVIDIA driver and the CUDA 12.x runtime (`nvidia/cuda:12.8.*-devel-ubuntu24.04` is what the build
used); if the runtime libraries are missing, `onstart-fast.sh` falls back to a source build, which
also needs `nvcc`.

> **Release status (2026-12-04):** `v1` is published — 94 MB, built on an RTX A6000 with CUDA
> 12.8 from the pinned PR head. The tarball contains the engine, the CPU vision tool, the terminal
> server, `engine/data`, and the Python venv; it excludes models, packs, and run configs.
> Template `qwen4-35b-a3b-a6000-strata` (826472) uses the public runner image
> `ghcr.io/aporb/qwen4-strata-sm86/runner:1` (this repo's workflow), which contains the onstart
> script at `/onstart.sh`; it downloads the 94 MB engine artifact and the model.

## Provenance

| item | value |
|---|---|
| upstream | [`Niko1221/Strata`](https://github.com/Niko1221/Strata) (MIT), release `v0.2.25` predates Qwen4 |
| change | [`Niko1221/Strata#7774`](https://github.com/Niko1221/Strata/pull/7774) — *[Engine] qwen4exp: Qwen4-35B-A3B (q4_lite) support* (open) |
| PR head repo | [`saatvik-viniak/Strata`](https://github.com/saatvik-viniak/Strata) |
| PR head branch | `qwen4-35b-a3b` |
| pinned commit | [`ac85058c`](https://github.com/saatvik-viniak/Strata/commit/ac85058cad203cbd5aa2ea726fe2156a162eb0ef) — `make_profile: fix the --n-layer global declaration`, 2026-12-04T07:18:26Z |
| public mirror | [`aporb/Strata`](https://github.com/aporb/Strata) — fork of `saatvik-viniak/Strata`, default branch `qwen4-35b-a3b`, tag `qwen4-35b-a3b-ac85058c` |

`v0.2.25` cannot load Qwen4-35B-A3B: its `qwen4_intake.py` still defaults to the Flash-Next
2560/48 shape. The tarball is built from the pinned PR head above, not from the release tag.

The engine is MIT-licensed. The upstream `LICENSE` is included in the tarball and the source
stays available at the pinned commit; redistribution here is under those terms.

## Release contract

| field | value |
|---|---|
| repo | `https://github.com/aporb/qwen4-strata-sm86` |
| release tag | `v1` |
| asset | `qwen4-strata-sm86-cuda128.tar.gz` |
| asset URL | `https://github.com/aporb/qwen4-strata-sm86/releases/download/v1/qwen4-strata-sm86-cuda128.tar.gz` |
| size / SHA-256 | **94 MB** / `8bdce651db5d4eea739295682cbe67f88ad8704b8b20dd57a051078772409e21` |

GitHub's per-asset limit is 2 GiB; `upload-artifact.sh` refuses a larger tarball rather than
publishing a truncated one. The published asset is 94 MB.

Measured components for a fresh rent (not yet timed end-to-end): artifact download + extract
seconds to ~1 minute, 32 GB model download, ~40 s Qwen4 trunk split/pack, ~22 s server load.
The source build it replaces took 820 s (13m40s) on the same host.

## Artifact layout

Extract at `/workspace`; the tarball has a `strata/` root, so the tree lands at
`/workspace/strata`.

| path | contents |
|---|---|
| `build-q4lite/strata` | CUDA engine, `-DSTRATA_GEOMETRY=q4_lite`, sm_86 |
| `build-vision/bin/strata-vision` | CPU picture reader (Qwen4 own-tower) |
| `.venv/` or `terminal/.venv/` | Python environment for the Terminal/server (`numpy`, `jinja2`, `regex`, `pyyaml`, `tqdm`, `requests`, `pillow`, `psutil`) |
| `terminal/` | Terminal CLI, `terminal/serve/server.py`, and the model tools (`qwen4_intake.py`, `qwen4_split_gguf.py`, `make_profile.py`, …) |
| `engine/data/` | included only when the build host has it |
| `LICENSE` | upstream MIT text |

The tarball deliberately contains **no model weights, no packs, no run configs, no keys**.
Model download, run-config generation, API-key handling and starting the server are the
caller template's job.

The venv keeps absolute paths (`/workspace/strata/...`). Build and extract at that exact path;
`onstart-fast.sh` recreates the venv if the path or the interpreter does not validate.

## How the build was made

Ubuntu 24.04, CUDA toolkit **12.8**, CMake ≥ 3.24, Ninja. The required flags:

```sh
cmake -S engine -B build-q4lite -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DSTRATA_ENABLE_CUDA=ON \
      -DSTRATA_NATIVE_EXPERTS=ON \
      -DSTRATA_GEOMETRY=q4_lite \
      -DCMAKE_CUDA_ARCHITECTURES=86 \
      -DSTRATA_BUILD_TESTS=OFF
cmake --build build-q4lite --target strata -j "$(nproc)"

cmake -S terminal/tools/vision -B build-vision -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build-vision --target strata-vision -j "$(nproc)"

python3 -m venv .venv
.venv/bin/pip install -r terminal/requirements.txt
```

`-DSTRATA_BUILD_TESTS=OFF` is a packaging flag: tests default **on** on x86 and add minutes to
the build. The vision reader is built portable (the default `-DSTRATA_PORTABLE=ON`) so the same
binary runs on any AVX2 Vast host; it picks its CPU kernel tier at run time.

The artifact targets **sm_86 only** (8.6 cubins). An sm_89/sm_120 card cannot run it; use the
source fallback with `CUDA_ARCH` set for that card.

## Use on a Vast.ai instance

```sh
curl -fsSL https://raw.githubusercontent.com/aporb/qwen4-strata-sm86/main/onstart-fast.sh \
  -o /workspace/onstart-fast.sh
bash /workspace/onstart-fast.sh /workspace/strata
```

`onstart-fast.sh` installs the few build/runtime packages, checks the GPU, HEADs the release
asset, downloads and extracts it, verifies both binaries, and validates the Python venv. If the
asset is missing (or corrupt, or a binary does not run), it clones `aporb/Strata` at the pinned
commit and builds the same tree. It never downloads a model and never creates an API key.

Knobs (environment variables):

| variable | default | meaning |
|---|---|---|
| `STRATA_ROOT` (or `$1`) | `/workspace/strata` | install path; keep `/workspace/strata` for the shipped venv |
| `ARTIFACT_REPO` | `aporb/qwen4-strata-sm86` | release repo |
| `RELEASE_TAG` | `v1` | release tag |
| `STRATA_COMMIT` | `ac85058cad203cbd5aa2ea726fe2156a162eb0ef` | source fallback commit |
| `CUDA_ARCH` | `86` | source-fallback architecture (also `native`) |
| `JOBS` | `nproc` | build parallelism (capped at 32 in the fallback) |
| `STRATA_SKIP_APT` | `0` | skip the apt step on an image that already has the toolchain |
| `SKIP_RELEASE` | `0` | skip the download and always build from source |
| `FORCE_REBUILD` | `0` | ignore an already-installed artifact and rebuild from source |

Outputs, in the same format as the other qwen4 onstart scripts:

| path | meaning |
|---|---|
| `/workspace/timeline.txt` | phase lines: `phase +Ns onstart +Ns boot HH:MM:SSZ` |
| `/workspace/strata-build.ready` | build phase complete |
| `/workspace/READY` | written only if absent; `kind=strata-build`, mode/commit/binary paths |
| `/workspace/onstart-fast.log` | full log (also on stdout) |

The caller appends its model-download, key and serving phases to `timeline.txt`, and overwrites
`READY` with the serving record once an authenticated `/v1/models` answers. `onstart-fast.sh`
will not clobber an existing `READY`.

## Publish or refresh the artifact

On the built host (build is at `/workspace/strata`):

```sh
GH_TOKEN=... ./upload-artifact.sh /workspace/strata
```

`upload-artifact.sh`:

1. requires `build-q4lite/strata`, `build-vision/bin/strata-vision`, `terminal/serve/server.py`,
   a working venv and the `LICENSE`;
2. tars `strata/` with `build-q4lite`, `build-vision`, the venv, `terminal/`, `engine/data`
   (when present) and `LICENSE`, excluding models, packs, run configs, logs, caches and
   `.env*`;
3. verifies the archive and its size, prints the SHA-256;
4. creates release `v1` if needed and uploads with `--clobber`.

To refresh without changing the tag, rebuild on a box and run the same command (the release
notes and asset are replaced). For a new pin: update `STRATA_COMMIT` in `onstart-fast.sh`,
rebuild, publish as `v2` (or overwrite `v1`), and update the size/SHA table above.

### Required GitHub permissions

`GH_TOKEN` must be a token for an account with **write access to `aporb/qwen4-strata-sm86`**:

- classic PAT: `repo` scope (public repo write);
- fine-grained PAT: **Contents: Read and write** on this repository, plus **Metadata: Read**.

`gh` also needs the token exported (`GH_TOKEN`); the script does not read any config file and
embeds no credentials. Reading/downloading the release is anonymous — the `onstart-fast.sh`
download needs no token.

## Measured spin-up

Measured 2026-12-04 on RTX A6000 (instance 64034967): the source engine built in **820 s**,
vision in another 9 s, and the full path (deps + venv + build + two quants) reached
authenticated ready **30m51s after rent**. The artifact path removes the build and venv;
its components are measured (32 GB model download, ~40 s pack conversion, 22 s server load),
but a fresh artifact-backed rent has not yet been timed end-to-end.

| path | build/compile | download+extract | wall to authenticated ready |
|---|---|---|---|
| source build (fallback) | **820 s** engine + 9 s vision | models + venv | **30m51s** (measured) |
| release `v1` | none | 94 MB artifact + 32 GB model | ~6–8 min expected, not yet timed |

Record a future run from `/workspace/timeline.txt` (`phase` deltas) and the rent timestamp.

## License

The scripts in this repository are provided under the MIT license. The redistributed engine and
Terminal are MIT-licensed work of Niko1221 and the Strata contributors; see `LICENSE`.
