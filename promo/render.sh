#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/promo"
mkdir -p "$out/stills" "$out/tmp"
export TMPDIR="$out/tmp"

# In a linked checkout the benchmark archive is next to the shared Git directory.
common="$(git rev-parse --path-format=absolute --git-common-dir)"
archive="$(dirname "$common")/.build"
export PATH="$archive/local-bin:$PATH"
media="${PROMO_MEDIA:-$archive/opt10x}"
for input in recordly_vs_metal_short.mp4 live_sample.mp4 camera_short.json record_results.json frames/code_2x.png; do
    test -r "$media/$input" || { echo "缺少 $media/$input，请设置 PROMO_MEDIA。" >&2; exit 1; }
done
for bin in swiftc ffmpeg ffprobe python3; do command -v "$bin" >/dev/null; done
start=$(date +%s)
swiftc -O -whole-module-optimization -module-cache-path "$out/cache" promo/*.swift -o "$out/studio"
"$out/studio" audio "$out/score.wav"
render_start=$(date +%s)
"$out/studio" frames "$media" 2> >(tee "$out/renderer.log" >&2) |
    ffmpeg -hide_banner -nostdin -loglevel warning -y \
        -f rawvideo -pixel_format bgra -video_size 1920x1080 -framerate 60 -i pipe:0 \
        -channel_layout stereo -i "$out/score.wav" -map 0:v:0 -map 1:a:0 \
        -vf "scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709" \
        -c:v libx264 -preset fast -profile:v high -level:v 4.2 -crf 16 \
        -color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv \
        -c:a aac -b:a 256k -ar 48000 -ac 2 -movflags +faststart \
        -metadata title="METAL-REC" "$out/metal-rec-launch.mp4"
end=$(date +%s)
printf '渲染及编码 %d 秒，含编译和音频 %d 秒\n' "$((end-render_start))" "$((end-start))" | tee "$out/timing.log"
python3 promo/verify.py
