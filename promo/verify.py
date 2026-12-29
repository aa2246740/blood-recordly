"""逐帧解码成片，检查音画规格并提取八幕剧照和 24 格分镜。"""
from fractions import Fraction
from pathlib import Path
import argparse
import json
import re
import struct
import subprocess

OUT = Path(__file__).resolve().parents[1] / ".build" / "promo"
HERO = [187, 437, 787, 1632, 2262, 2520, 3023, 3402]
CONTACT = [
    42, 187, 437, 643, 787, 873, 985, 1041,
    1156, 1348, 1440, 1632, 1890, 2040, 2262, 2520,
    2720, 3023, 3140, 3185, 3230, 3275, 3341, 3402,
]


def ffmpeg(movie, *args, level="error"):
    result = subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-y", "-v", level, "-xerror", "-i", movie, *args],
        capture_output=True, text=True,
    )
    if result.returncode or (level == "error" and result.stderr):
        raise RuntimeError(result.stderr[-2000:])
    return result.stderr


def atom_offsets(movie):
    offsets = {}
    with movie.open("rb") as stream:
        while stream.tell() < movie.stat().st_size:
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


def check_movie(movie, lang):
    info = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", movie
    ]))
    (OUT / f"ffprobe_{lang}.json").write_text(json.dumps(info, indent=2))
    video, audio = info["streams"]
    assert (video["width"], video["height"]) == (1920, 1080)
    assert video["codec_name"] == "h264" and video["profile"] == "High"
    assert video["avg_frame_rate"] == video["r_frame_rate"] == "60/1"
    assert video["nb_frames"] == "3480" and video["pix_fmt"] == "yuv420p"
    assert all(video[k] == "bt709" for k in ("color_space", "color_transfer", "color_primaries"))
    assert video["color_range"] == "tv"
    pts = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts",
        "-of", "csv=p=0", movie,
    ], text=True)
    step = Fraction(1, 60) / Fraction(video["time_base"])
    assert sorted(map(int, pts.splitlines())) == [n * step for n in range(3480)], "帧时间戳不连续"
    assert (audio["codec_name"], audio["sample_rate"], audio["channel_layout"]) == ("aac", "48000", "stereo")
    delta = abs(float(video["duration"]) - float(audio["duration"]))
    assert delta == 0 and float(video["duration"]) == 58.0
    assert float(video["start_time"]) == float(audio["start_time"]) == 0
    assert video["tags"]["language"] == {"zh": "zho", "en": "eng"}[lang]
    offsets = atom_offsets(movie)
    assert offsets["moov"] < offsets["mdat"]
    ffmpeg(movie, "-map", "0", "-f", "null", "-")
    return {
        "language": lang, "seconds": 58, "frames": 3480, "decode_errors": 0,
        "resolution": [video["width"], video["height"]], "fps": video["avg_frame_rate"],
        "constant_frame_spacing": True, "audio_hz": int(audio["sample_rate"]), "channels": audio["channels"],
        "color": video["color_space"], "faststart": True, "delta_seconds": delta, "atoms": offsets,
    }


def check_sound(movie, lang):
    report = ffmpeg(movie, "-vn", "-af", "ebur128=peak=true,astats,silencedetect=n=-60dB:d=0.4",
                    "-f", "null", "-", level="info")
    (OUT / f"audio_{lang}.log").write_text(report)
    summary = report.split("Summary:")[-1]
    overall = report.split("Overall")[-1]

    def metric(name, text):
        return float(re.search(name + r":\s+(-?[\d.]+)", text).group(1))

    integrated = metric("I", summary)
    peak = metric("Peak", summary)
    spread = metric("LRA", summary)
    dc = metric("DC offset", overall)
    dbfs = metric("Peak level dB", overall)
    assert -14.1 <= integrated <= -13.9 and peak < -1.0 and dbfs <= -1
    assert spread > 1 and abs(dc) < 0.001 and "silence_start" not in report
    assert metric("Number of NaNs", overall) == metric("Number of Infs", overall) == 0
    return dict(LUFS=integrated, dBTP=peak, LRA=spread, dc_offset=dc, peak_dBFS=dbfs)


def stills(movie, lang):
    assert len(CONTACT) == 24 and len(HERO) == 8

    def select(indices):
        return "select='" + "+".join(f"eq(n,{i})" for i in indices) + "'"

    (OUT / f"stills_{lang}").mkdir(exist_ok=True)
    graph = (f"[0:v]split=2[full][small];[full]{select(HERO)}[heroes];"
             f"[small]{select(CONTACT)},scale=480:270:flags=lanczos,tile=4x6[sheet]")
    ffmpeg(movie, "-filter_complex", graph, "-map", "[heroes]", "-fps_mode", "vfr",
           OUT / f"stills_{lang}" / "scene_%02d.png", "-map", "[sheet]", "-frames:v", "1",
           "-update", "1", OUT / f"contact_sheet_{lang}.png")
    for i in range(1, 9):
        with (OUT / f"stills_{lang}" / f"scene_{i:02d}.png").open("rb") as png:
            assert struct.unpack(">II", png.read(24)[16:24]) == (1920, 1080)


def verify(lang):
    movie = OUT / f"metal-rec-launch-{lang}.mp4"
    checks = check_movie(movie, lang)
    checks["sound"] = check_sound(movie, lang)
    stills(movie, lang)
    checks["hero_frames"] = HERO
    checks["contact_frames"] = CONTACT
    (OUT / f"checks_{lang}.json").write_text(json.dumps(checks, indent=2))
    print(json.dumps(checks, indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("language", nargs="?", default="all", choices=["zh", "en", "all"])
    selection = parser.parse_args().language
    for language in (["zh", "en"] if selection == "all" else [selection]):
        verify(language)
