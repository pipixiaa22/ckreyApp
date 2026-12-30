"""Independent MP4 checks for FilmBench and the 7-second reference.
Needs ffmpeg, ffprobe and numpy. Reads the encoded files, not Swift state.
"""
import json
import math
import subprocess
import sys
from pathlib import Path
import numpy as np


def decode(movie, start, options):
    cmd = ["ffmpeg", "-nostdin", "-v", "error", "-ss", f"{start:.9f}", "-i", str(movie), *options, "-"]
    return subprocess.check_output(cmd)


def verify(file, seconds, events):
    data = subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(file)])
    streams = {s["codec_type"]: s for s in json.loads(data)["streams"]}
    video, sound = streams["video"], streams["audio"]
    assert video["codec_name"] == "h264" and video["r_frame_rate"] == "30/1"
    assert video["color_space"] == video["color_transfer"] == video["color_primaries"] == "bt709"
    assert (video["width"], video["height"]) == (1080, 1920)
    assert int(video["nb_frames"]) == seconds * 30
    assert sound["codec_name"] == "aac" and sound["sample_rate"] == "48000" and sound["channels"] == 2
    for stream in (video, sound):
        assert abs(float(stream["start_time"])) < 0.00001
        assert abs(float(stream["duration"]) - seconds) <= 1 / 30
    print(f"{file.name} {seconds}s · {video['nb_frames']} frames · 1080x1920 BT.709 H.264 30fps AAC 48kHz stereo")
    for when, index in events:
        samples = decode(file, when - 0.1, ["-t", "0.20", "-vn", "-ac", "1", "-ar", "48000", "-f", "f32le"])
        pulse = np.flatnonzero(np.abs(np.frombuffer(samples, np.float32)) > 0.15)
        assert pulse.size
        audio_offset = (int(pulse[0]) - 4800) / 48000
        x, y = (342 if index % 2 == 0 else 735), 300 + 350 * index
        target = math.ceil(when * 30 - 1e-6)
        frames = decode(file, (target - 1) / 30, [
            "-frames:v", "3", "-vf", f"crop=300:110:{x-150}:{y-55},format=gray", "-an", "-f", "rawvideo"
        ])
        frames = np.frombuffer(frames, np.uint8).reshape(3, 110, 300)
        before = frames[0].astype(float)
        diff = (before[None, :, :] - frames).max(axis=0)
        assert before.mean() > 150 and (diff > 40).sum() >= 50, (when, before.mean(), (diff > 40).sum())
        reveal = np.count_nonzero(before[None, :, :] - frames > 40, axis=(1, 2))
        first = int(np.flatnonzero(reveal > 40)[0]) - 1
        delta = (target + first) / 30 - when - audio_offset
        print(f"  @{when:.2f}s pulse {audio_offset*1000:+.2f}ms, first glyph vs expected {first:+} frames, A/V {delta*1000:+.2f}ms, dark pixels {list(map(int,reveal))}")
        assert abs(audio_offset) <= 1 / 30 and abs(delta) <= 1 / 30 and first == 0


if __name__ == "__main__":
    folder = Path(".build/film-benchmark")
    if len(sys.argv) > 1:
        verify(Path(sys.argv[1]), 7, [(0.70, 0), (2.10, 1), (3.30, 2), (5.60, 0)])
    for count in [12, 120]:
        seconds = 5 * count
        verify(folder / f"bench-{count}.mp4", seconds,
               [(0.7, 0), (seconds / 2 + 0.7, 0), (seconds - 1.45, 3)])
