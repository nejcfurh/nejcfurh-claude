#!/usr/bin/env bash
# Contact sheet of a video (N evenly spaced frames) or of a directory of PNGs.
# Usage: contact-sheet.sh <video.mp4|frames-dir> <out.png> [count=24] [cols=6]
set -euo pipefail
src="${1:?video.mp4 or frames dir}"
out="${2:?out.png}"
count="${3:-24}"
cols="${4:-6}"
rows=$(( (count + cols - 1) / cols ))
if [[ -d "$src" ]]; then
  ffmpeg -y -loglevel error -framerate 1 -pattern_type glob -i "${src}/*.png" \
    -vf "scale=320:-1,drawtext=text='%{n}':x=6:y=6:fontsize=20:fontcolor=white:box=1:boxcolor=black@0.5,tile=${cols}x${rows}" \
    -frames:v 1 "$out"
else
  dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$src")
  # drawtext labels each tile with its source time, so a frame can be found again.
  ffmpeg -y -loglevel error -i "$src" \
    -vf "fps=${count}/${dur},drawtext=text='%{pts\:hms}':x=6:y=6:fontsize=28:fontcolor=white:box=1:boxcolor=black@0.5,scale=320:-1,tile=${cols}x${rows}" \
    -frames:v 1 "$out"
fi
echo "wrote $out"
