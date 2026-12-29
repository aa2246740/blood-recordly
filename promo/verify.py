"""逐帧解码成片，检查音画规格并提取八幕剧照和 24 格分镜。"""
from pathlib import Path
import json
import re
import struct
import subprocess

OUT = Path(__file__).resolve().parents[1] / ".build" / "promo"
MOVIE = OUT / "metal-rec-launch.mp4"
HERO = [217, 550, 829, 1104, 1323, 1690, 1980, 2462]
CONTACT = [
    39, 92, 217, 409, 550, 646, 744, 829,
    958, 1104, 1323, 1482, 1544, 1610, 1690, 1772,
    1905, 1980, 2072, 2106, 2206, 2263, 2350, 2462,
]


def ffmpeg(*args, level="error"):
    result = subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-y", "-v", level, "-xerror", "-i", MOVIE, *args],
        capture_output=True, text=True,
    )
    if result.returncode or (level == "error" and result.stderr):
        raise RuntimeError(result.stderr[-2000:])
    return result.stderr


def atom_offsets():
    offsets = {}
    with MOVIE.open("rb") as stream:
        while stream.tell() < MOVIE.stat().st_size:
            start = stream.tell()
            size, atom = struct.unpack(">I4s", stream.read(8))
            if size == 1:
                size = struct.unpack(">Q", stream.read(8))[0]
            offsets[atom.decode("ascii")] = start
            if size == 0:
                break
            assert size >= 8
            stream.seek(start + size)
    return offsets


def check_movie():
    info = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", MOVIE
    ]))
    (OUT / "ffprobe.json").write_text(json.dumps(info, indent=2))
    video, audio = info["streams"]
    assert (video["width"], video["height"]) == (1920, 1080)
    assert video["codec_name"] == "h264" and video["profile"] == "High"
    assert video["avg_frame_rate"] == video["r_frame_rate"] == "60/1"
    assert video["nb_frames"] == "2531" and video["pix_fmt"] == "yuv420p"
    assert all(video[k] == "bt709" for k in ("color_space", "color_transfer", "color_primaries"))
    assert (audio["codec_name"], audio["sample_rate"], audio["channel_layout"]) == ("aac", "48000", "stereo")
    delta = abs(float(video["duration"]) - float(audio["duration"]))
    assert delta <= 0.08
    offsets = atom_offsets()
    assert offsets["moov"] < offsets["mdat"]
    ffmpeg("-map", "0", "-f", "null", "-")
    return {"frames": 2531, "decode_errors": 0, "delta_seconds": delta, "atoms": offsets}


def check_sound():
    report = ffmpeg("-vn", "-af", "ebur128=peak=true,astats,silencedetect=n=-60dB:d=0.4",
                    "-f", "null", "-", level="info")
    (OUT / "audio.log").write_text(report)
    summary = report.split("Summary:")[-1]
    overall = report.split("Overall")[-1]

    def metric(name, text):
        return float(re.search(name + r":\s+(-?[\d.]+)", text).group(1))

    integrated = metric("I", summary)
    peak = metric("Peak", summary)
    spread = metric("LRA", summary)
    dc = metric("DC offset", overall)
    dbfs = metric("Peak level dB", overall)
    assert -18 <= integrated <= -11 and peak <= -0.5 and dbfs <= -1
    assert spread > 1 and abs(dc) < 0.001 and "silence_start" not in report
    assert metric("Number of NaNs", overall) == metric("Number of Infs", overall) == 0
    return dict(LUFS=integrated, dBTP=peak, LRA=spread, dc_offset=dc, peak_dBFS=dbfs)


def stills():
    assert len(CONTACT) == 24 and len(HERO) == 8

    def select(indices):
        return "select='" + "+".join(f"eq(n,{i})" for i in indices) + "'"

    (OUT / "stills").mkdir(exist_ok=True)
    graph = (f"[0:v]split=2[full][small];[full]{select(HERO)}[heroes];"
             f"[small]{select(CONTACT)},scale=480:270:flags=lanczos,tile=4x6[sheet]")
    ffmpeg("-filter_complex", graph, "-map", "[heroes]", "-fps_mode", "vfr",
           OUT / "stills" / "scene_%02d.png", "-map", "[sheet]", "-frames:v", "1",
           "-update", "1", OUT / "contact_sheet.png")
    for i in range(1, 9):
        with (OUT / "stills" / f"scene_{i:02d}.png").open("rb") as png:
            assert struct.unpack(">II", png.read(24)[16:24]) == (1920, 1080)


if __name__ == "__main__":
    checks = check_movie()
    checks["sound"] = check_sound()
    stills()
    checks["hero_frames"] = HERO
    checks["contact_frames"] = CONTACT
    (OUT / "checks.json").write_text(json.dumps(checks, indent=2))
    print(json.dumps(checks, indent=2))
