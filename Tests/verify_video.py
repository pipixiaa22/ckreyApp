"""Match each rendered frame to the known source, independent of AVFoundation."""
import sys
from pathlib import Path
import cv2
import numpy as np

root = Path(sys.argv[1])
if not (root / "test.mp4").exists():
    raise SystemExit(0)

def read(name):
    capture = cv2.VideoCapture(str(root / (name+".mp4")))
    frames = []
    # Exclude the added text and optional picture-in-picture layer.
    mask = np.ones((180,320),bool)
    mask[45:135,90:230] = False
    mask[:85,:130] = False
    while True:
        ok, frame = capture.read()
        if not ok:
            break
        frames.append(frame[:,:320][mask].astype(np.int16))
    capture.release()
    return np.stack(frames)

source = read("test")
expected = [i for i in range(3,45) if i not in range(10,17) and i not in range(22,25)]
for name in ["normal","reverse","muted","dual","overlay"]:
    frames = read(name)
    order = [int(np.abs(source-frame).mean(axis=(1,2)).argmin()) for frame in frames]
    assert order == (expected if name == "normal" else expected[::-1]), (name,order)
print("✓ All 160 output frames match the expected source order")
