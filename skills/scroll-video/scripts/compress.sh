#!/usr/bin/env bash
# Smallest H.264 that keeps VMAF (mean) at or above the target against the
# master: binary search over CRF, x264 veryslow. Prints the ladder.
# Usage: compress.sh <master.mp4> <out.mp4> [target_vmaf=90] [crf_lo=18] [crf_hi=40]
set -euo pipefail
# bc and jq print "." decimals; a comma-decimal locale makes printf reject them.
export LC_ALL=C
master="${1:?master.mp4}"
out="${2:?out.mp4}"
target="${3:-90}"
lo="${4:-18}"
hi="${5:-40}"
# The ladder lives beside the output, not in $TMPDIR: the sandbox's temp dir
# is not always writable, and the encodes are worth keeping for the report.
work="${out}.ladder"
mkdir -p "$work"
threads=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)

score() {
  local crf="$1" enc="$work/crf$1.mp4" log="$work/crf$1.json"
  if [[ ! -f "$enc" ]]; then
    ffmpeg -y -loglevel error -i "$master" -c:v libx264 -preset veryslow -crf "$crf" \
      -pix_fmt yuv420p -movflags +faststart -an "$enc"
    ffmpeg -loglevel error -i "$enc" -i "$master" \
      -lavfi "[0:v][1:v]libvmaf=n_threads=${threads}:log_fmt=json:log_path=${log}" -f null -
  fi
  local mean size
  mean=$(jq -r '.pooled_metrics.vmaf.mean' "$log")
  size=$(stat -f %z "$enc")
  awk -v c="$crf" -v s="$size" -v m="$mean" 'BEGIN { printf "crf %-3s size %6.2f MB  vmaf %.2f\n", c, s / 1048576, m }' >&2
  echo "$mean"
}

best=""
while (( lo <= hi )); do
  mid=$(( (lo + hi) / 2 ))
  mean=$(score "$mid")
  if awk -v m="$mean" -v t="$target" 'BEGIN { exit !(m >= t) }'; then best="$mid"; lo=$(( mid + 1 )); else hi=$(( mid - 1 )); fi
done
if [[ -z "$best" ]]; then
  echo "no CRF in range reaches VMAF $target; lowest tried: $lo" >&2
  exit 1
fi
cp "$work/crf$best.mp4" "$out"
echo "chose crf $best → $out ($(stat -f %z "$out") bytes, vmaf $(jq -r '.pooled_metrics.vmaf.mean' "$work/crf$best.json"))"
echo "ladder kept in $work"
