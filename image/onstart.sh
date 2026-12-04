#!/bin/bash
set -euo pipefail
WS=/workspace; T0=$(date +%s)
mkdir -p "$WS"
TS(){ echo "$(date -u +%FT%TZ) +$(( $(date +%s)-T0 ))s $*" | tee -a $WS/timeline.txt; }
exec >>$WS/provision.log 2>&1
TS "onstart begin"
export DEBIAN_FRONTEND=noninteractive HF_HUB_ENABLE_HF_XET=0 HF_HOME=$WS/hf
apt-get update -qq
apt-get install -y -qq curl ca-certificates python3-venv python3-pip pciutils libjpeg-dev zlib1g-dev >/dev/null
pip3 install --break-system-packages -q "huggingface_hub[cli]"
TS "deps"

# Prebuilt engine + vision + venv (94 MB), built from strta qwen4-35b-a3b @ ac85058c
curl -fL --retry 3 -o $WS/strata-build.tar.gz \
  https://github.com/aporb/qwen4-strata-sm86/releases/download/v1/qwen4-strata-sm86-cuda128.tar.gz
tar xzf $WS/strata-build.tar.gz -C $WS
rm -f $WS/strata-build.tar.gz
TS "artifact extracted"

M=$WS/models/qwen4; mkdir -p $M
hf download unsloth/Qwen4-35B-A3B-GGUF --include "UD-IQ4_XS/*" --local-dir $M >/dev/null
TS "quant downloaded"
hf download unsloth/Qwen4-35B-A3B-GGUF --include "mmproj-BF16.gguf" --local-dir $M >/dev/null
TS "mmproj downloaded"

PY=$WS/strata/.venv/bin/python
cd $WS/strata
$PY terminal/tools/qwen4_split_gguf.py \
  --gguf $M/UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf \
  --out $WS/qwen4-iq4xs-trunk40.gguf >/dev/null
$PY terminal/tools/iq_pack.py --gguf $WS/qwen4-iq4xs-trunk40.gguf --out $WS/pack-iq4xs --compat-bf16 >/dev/null
$PY terminal/tools/make_profile.py --no-base --n-layer 40 --n-expert 256 --out $WS/expert-profile.bin >/dev/null
TS "pack ready"

KEY=${STRATA_API_KEY:-$(openssl rand -hex 24)}
printf '%s\n' "$KEY" > $WS/strata-api-key.txt; chmod 600 $WS/strata-api-key.txt
cat > $WS/strata-config.json <<JSON
{
 "exe": "$WS/strata/build-q4lite/strata",
 "cwd": "$WS/strata",
 "model_name": "qwen4-35b-a3b",
 "tokenizer": "$WS/pack-iq4xs/tokenizer",
 "args": ["--pack", "$WS/pack-iq4xs", "--native", "$WS/qwen4-iq4xs-trunk40.gguf",
          "--native-dense-gguf", "$WS/qwen4-iq4xs-trunk40.gguf",
          "--ple-gguf", "$M/UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf",
          "--expert-profile", "$WS/expert-profile.bin", "--expert-cache", "auto",
          "--prefill", "4096", "--max-context", "262144", "--kv", "int8",
          "--spec", "2", "--vram-reserve-mib", "512", "--kv-resident", "20480",
          "--conversation-cache-mib", "2048"],
 "gpu": [0], "parallel": 1,
 "env": {"CUDA_DEVICE_ORDER": "PCI_BUS_ID", "STRATA_NO_ARENA_THP": "1"},
 "vision": {"exe": "$WS/strata/build-vision/bin/strata-vision",
            "mmproj": "$M/mmproj-BF16.gguf", "model": "$WS/qwen4-iq4xs-trunk40.gguf",
            "gpu": false, "max_tokens": 300, "threads": 28}
}
JSON
cd $WS/strata/terminal
setsid nohup ../.venv/bin/python -m serve.server --engine strata --config $WS/strata-config.json \
  --host 0.0.0.0 --port 8080 --api-key "$KEY" >>$WS/strata-server.log 2>&1 </dev/null &
TS "server launched"
for _ in $(seq 1 120); do
  if curl -sf -H "Authorization: Bearer $KEY" http://127.0.0.1:8080/v1/models >/dev/null; then
    TS "authenticated /v1/models 200"; touch $WS/READY; TS "READY"; exec sleep infinity
  fi
  sleep 5
done
TS "server did not become ready"; tail -40 $WS/strata-server.log; exec sleep infinity
