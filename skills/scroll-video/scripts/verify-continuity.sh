#!/usr/bin/env bash
# Per-frame luma difference of a scroll video. A near-zero difference while
# the page is supposed to be scrolling is a repeated frame: a stall or a
# duplicate. Reads the holds from the sidecar the capture wrote.
#
# Usage: verify-continuity.sh <video.mp4> [sidecar.plan.json] [threshold=0.05]
set -euo pipefail
video="${1:?video.mp4}"
sidecar="${2:-${video}.plan.json}"
threshold="${3:-0.05}"
hold_start=0; hold_end=0; fps=60; planned=0
if [[ -f "$sidecar" ]]; then
  read -r hold_start hold_end fps planned < <(jq -r '[.holdStart, .holdEnd, .fps, .total] | @tsv' "$sidecar")
fi
csv="${video}.continuity.csv"
ffprobe -v error -f lavfi "movie=${video},tblend=all_mode=difference,signalstats" \
  -show_entries frame=pts_time:frame_tags=lavfi.signalstats.YAVG -of csv=p=0 > "$csv"
total_frames=$(wc -l < "$csv" | tr -d ' ')
duration=$(awk -F, 'END { print $1 }' "$csv")
# The scroll window ends before the end hold; a clip capped with --frames
# stops before that hold, so its window runs to the end of the clip.
win_end=$(awk -v d="$duration" -v p="$planned" -v he="$hold_end" 'BEGIN { e = p - he; print (p > 0 && e < d) ? e : d }')
echo "frames=$total_frames duration=${duration}s window=${hold_start}s–${win_end}s threshold=$threshold"
if (( $(awk -v a="$hold_start" -v b="$win_end" 'BEGIN { print (b - a < 0.5) }') )); then
  echo "window shorter than 0.5 s: nothing to check (clip capped inside the start hold?)"
  exit 2
fi
# A frame is a repeat when its difference is near zero in absolute terms, or
# under 20 % of the median difference of its 30 neighbours: a re-encoded
# duplicate carries ~0.1 of codec noise, which an absolute floor alone misses.
# tblend's first output frame is the blend of frame 0 with itself: skip it.
awk -F, -v hs="$hold_start" -v we="$win_end" -v th="$threshold" -v ratio=0.2 -v win=15 '
  NR > 1 { t[n] = $1; v[n] = $2; n++ }
  END {
    for (i = 0; i < n; i++) {
      if (t[i] <= hs || t[i] >= we) continue
      m = 0
      for (j = i - win; j <= i + win; j++) { if (j < 0 || j >= n || j == i) continue; nb[m++] = v[j] }
      for (a = 1; a < m; a++) { x = nb[a]; b = a - 1; while (b >= 0 && nb[b] > x) { nb[b + 1] = nb[b]; b-- } nb[b + 1] = x }
      med = (m % 2) ? nb[int(m / 2)] : (nb[m / 2 - 1] + nb[m / 2]) / 2
      if (v[i] < th || v[i] < ratio * med) print t[i]
    }
  }
' "$csv" > "${csv}.low"
low=$(wc -l < "${csv}.low" | tr -d ' ')
if [[ "$low" -eq 0 ]]; then
  echo "OK: no near-zero frame differences inside the scroll window"
  exit 0
fi
echo "$low repeated frames inside the scroll window (YAVG < $threshold, or < 20 % of the neighbours' median):"
# Collapse into ranges; a run of 3+ at a point where the page should move is a stall.
awk -v fps="$fps" '
  NR == 1 { start = $1; prev = $1; n = 1; next }
  { if ($1 - prev > 1.5 / fps) { printf "  %.2fs–%.2fs (%d frames)\n", start, prev, n; start = $1; n = 0 } prev = $1; n++ }
  END { printf "  %.2fs–%.2fs (%d frames)\n", start, prev, n }
' "${csv}.low"
echo "Look at the saved frames around each range: a pinned section with nothing moving is a genuine still; a transitional one is a stall."
exit 1
