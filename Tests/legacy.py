"""Interoperability fixture producer and independent reader using the original app."""
import os
import sys
from pathlib import Path

os.environ['QT_QPA_PLATFORM'] = 'offscreen'
os.environ['SBE_DISABLE_SAVED_COLLAGE_DEFAULTS'] = '1'
sys.path.insert(0, os.environ["SBE_LEGACY_ROOT"])
from PyQt6.QtWidgets import QApplication
from PyQt6.QtGui import QPixmap, QColor
from canvas import PhotoScene
from editor_controller import EditorController
from inspector_dock import STYLE_LABELS
from project_store import ProjectStore
from project_scene import capture, restore, thumbnail
from speedlines import SpeedLinesItem
from photo_effects import Adjustments

app = QApplication([])
root = Path(sys.argv[2])
store = ProjectStore(root / ('old' if sys.argv[1] == 'make' else 'reimport'))
scene = PhotoScene()
ctl = EditorController(scene)
def solid(color):
    pm = QPixmap(800, 600)
    pm.fill(QColor(color))
    return pm

def save(name):
    store.save(name, name, None, capture(scene), thumbnail(scene))
    store.export_file(name, name, root / (name+'.sbe'))
    scene.reset_project()

if sys.argv[1] == 'make':
    for i,style in enumerate(STYLE_LABELS):
        scene.install_media(solid('#699bc5'))
        b = ctl.add_bubble(400,300,style)
        if b.is_lobed():
            b.set_lobe_text(0,'巴士要来了')
            b.set_lobe_text(1,'快跑！')
        else:
            b.set_text('今天\n下雪了！')
        b.set_tail_count(3)
        b.set_tail_shape(['wedge','curved','line','dots'][i%4])
        if style == 'round':
            b.set_inset_pixmap(solid('#c64c18'))
            b.set_shadow({'enabled':True})
            b.set_accents(['ticks','bolt'])
        save(style)
    for mode in ['collage','manga','multi']:
        if mode == 'collage':
            scene.enable_collage_mode()
        else:
            scene.enable_manga_mode()
            if mode == 'multi':
                scene.apply_manga_layout_preset(7,'Action')
            else:
                scene.set_manga_layout_setting('split_angle',-23)
        panel = scene._manga_panels[0]
        panel.set_image_state((solid('orange'),1.75,.12,-.25))
        panel.effects.apply(Adjustments(blur=32,darken=55))
        frame = panel.sceneBoundingRect()
        r = ctl.add_redaction(100,100,'pixelate')
        r.attach_to_page_panel(0,frame)
        lines = SpeedLinesItem(frame)
        lines._page_panel_index = 0
        scene.addItem(lines)
        save(mode)
    scene.install_media(solid('green'))
    scene.enable_dual_mode()
    scene.install_right_media(solid('yellow'))
    scene.enable_meme_mode()
    b = ctl.add_bubble(200,200,'text')
    b.set_text('星空\n夜色')
    b.fit_text_to_box()
    save('dual')
    from zipfile import ZipFile
    with ZipFile(root/"oval.sbe") as original, ZipFile(root/"tampered.sbe","w") as target:
        for key in original.namelist():
            data = original.read(key)
            if key.startswith("assets/"):
                data = b"broken"
            target.writestr(key, data)
else:
    output = list((root / 'roundtrip').glob('*.sbe'))
    assert len(output) >= 24
    accepted, refused = 0, 0
    for path in output:
        if path.name in {"v3-1.sbe", "v3-2.sbe"}:
            try:
                store.read_file(path)
            except ValueError as exc:
                assert "版本" in str(exc)
                refused += 1
                continue
            raise AssertionError("Qt must refuse the v3 envelope")
        name, doc = store.read_file(path)
        accepted += 1
        restore(scene,doc,store)
        assert not thumbnail(scene).isNull()
        captured = capture(scene)
        assert len(captured['layers']) == len(doc['layers'])
        if path.name == "video.sbe":
            for key in ("trim","cuts","reverse","speed","muted"):
                expected = doc["base"][key]
                actual = captured["base"][key]
                if key == "cuts":
                    actual = [list(pair) for pair in actual]
                assert actual == expected, (key, actual, expected)
            print("✓ Qt preserved trim, cuts, reverse, playback speed and mute settings")
        scene.reset_project()
    expected_count = 30 + int((root / "test.mp4").exists())
    assert accepted >= expected_count and refused == 2
    print('Qt successfully reopened', accepted, 'native archives and rejected', refused, 'v3 archives')
