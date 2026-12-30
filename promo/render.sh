#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/promo"
mkdir -p "$out/tmp"
case "${1:-all}" in
    zh|en) languages=("$1") ;;
    all) languages=(zh en) ;;
    *) echo "用法  ./promo/render.sh [all|zh|en]" >&2; exit 2 ;;
esac
export TMPDIR="$out/tmp"

# In a linked checkout the benchmark archive is next to the shared Git directory.
common="$(git rev-parse --path-format=absolute --git-common-dir)"
archive="$(dirname "$common")/.build"
export PATH="$archive/local-bin:$PATH"
media="${PROMO_MEDIA:-$archive/opt10x}"
export PROMO_UI="${PROMO_UI:-$archive/ui-shots}"
export PROMO_UI_ZH="${PROMO_UI_ZH:-$PROMO_UI}"
export PROMO_UI_EN="${PROMO_UI_EN:-$archive/ui-shots-en}"
for lang in "${languages[@]}"; do
    dir="$PROMO_UI_ZH"
    if [[ "$lang" == en && -d "$PROMO_UI_EN" ]]; then dir="$PROMO_UI_EN"; fi
    for input in 05_floating_launch_bar.png 01_capture_hud.png 02_editor_overview.png 03_editor_zoom_tab.png 04_export_sheet.png; do
        test -r "$dir/$input" || { echo "缺少 $dir/${input}，请设置 PROMO_UI_ZH / PROMO_UI_EN。" >&2; exit 1; }
    done
done
for input in recordly_vs_metal_short.mp4 live_sample.mp4 camera_short.json record_results.json frames/code_2x.png; do
    test -r "$media/$input" || { echo "缺少 $media/${input}，请设置 PROMO_MEDIA。" >&2; exit 1; }
done
for bin in swiftc ffmpeg ffprobe python3; do command -v "$bin" >/dev/null; done
start=$(date +%s)
swiftc -O -whole-module-optimization -module-cache-path "$out/cache" promo/*.swift -o "$out/studio-v3"
"$out/studio-v3" audio "$out/score-v3.wav"
for lang in "${languages[@]}"; do
    iso=eng
    if [[ "$lang" == zh ]]; then iso=zho; fi
    render_start=$(date +%s)
    "$out/studio-v3" frames "$media" --lang "$lang" 2> >(tee "$out/renderer_$lang.log" >&2) |
        ffmpeg -hide_banner -nostdin -loglevel warning -y \
            -f rawvideo -pixel_format bgra -video_size 1920x1080 -framerate 60 -i pipe:0 \
            -channel_layout stereo -i "$out/score-v3.wav" -map 0:v:0 -map 1:a:0 \
            -vf "scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709" \
            -c:v libx264 -preset fast -profile:v high -level:v 4.2 -crf 16 \
            -color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv \
            -c:a aac -b:a 256k -ar 48000 -ac 2 -movflags +faststart \
            -metadata:s:v:0 language="$iso" -metadata title="METAL-REC" "$out/metal-rec-launch-$lang.mp4"
    end=$(date +%s)
    printf '%s 渲染及编码 %d 秒\n' "$lang" "$((end-render_start))" | tee "$out/timing_$lang.log"
    python3 promo/verify.py "$lang"
done
printf '含编译、配乐、渲染及验收共 %d 秒\n' "$(( $(date +%s) - start ))" | tee "$out/timing-v3.log"
