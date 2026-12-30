"""Render the same saved project in both implementations, without altering the editor."""
import os, sys, time, statistics, tempfile
from pathlib import Path
os.environ["QT_QPA_PLATFORM"] = "offscreen"
os.environ["SBE_DISABLE_SAVED_COLLAGE_DEFAULTS"] = "1"
sys.path.insert(0, os.environ["SBE_LEGACY_ROOT"])
from PyQt6.QtCore import QRectF,Qt
from PyQt6.QtGui import QColor,QImage,QPixmap,QPainter,QFontDatabase
from PyQt6.QtWidgets import QApplication
from canvas import PhotoScene
from editor_controller import EditorController
from project_store import ProjectStore
from project_scene import capture,thumbnail,restore

app = QApplication([])
for path in Path("fonts").glob("*.ttf"):
    QFontDatabase.addApplicationFont(str(path))
with tempfile.TemporaryDirectory() as root:
    store = ProjectStore(root)
    scene = PhotoScene()
    photo = QPixmap(3840,2160)
    photo.fill(QColor("#63758a"))
    scene.install_media(photo)
    ctl = EditorController(scene)
    for n in range(16):
        bubble = ctl.add_bubble(450+(n%4)*900,260+(n//4)*530,style=("oval","cloud","wobbly","burst")[n%4])
        bubble.set_text("A speech bubble")
    scene.clearSelection()
    store.save("4k","4k",None,capture(scene),thumbnail(scene))
    store.export_file("4k","4k",Path(sys.argv[1])/"4k.sbe")
    for width in (1280,2560,3840):
        image = QImage(width,width*9//16,QImage.Format.Format_ARGB32_Premultiplied)
        def draw():
            image.fill(Qt.GlobalColor.transparent)
            painter = QPainter(image)
            scene.render(painter,QRectF(image.rect()),scene.sceneRect())
            painter.end()
        draw()
        times = []
        for _ in range(30):
            start = time.perf_counter()
            draw()
            times.append((time.perf_counter()-start)*1000)
        times.sort()
        print(f"{width}px Qt full median {statistics.median(times):.3f} · p95 {times[28]:.3f} · max {times[29]:.3f}")
    scene.reset_project()
