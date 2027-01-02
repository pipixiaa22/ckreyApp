"use strict";

// Runs in the isolated world of the acknowledged image editor only.
// Never add the cover to the gallery or click an action outside its dialog.
async function fillCover(site, count, parts) {
  const dy = site === "douyin";
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
  const route = () => dy ?
    location.origin === "https://creator.douyin.com" && ["/creator-micro/content/post/image", "/creator-micro/content/publish/poster/"].includes(location.pathname) :
    location.origin === "https://cp.kuaishou.com" && location.pathname.startsWith("/article/publish/");
  const visible = el => el.getClientRects().length && getComputedStyle(el).visibility !== "hidden";
  const only = list => list.length === 1 ? list[0] : null;
  const normalize = s => s.replace(/\s/g, "");
  function label(text, root = document.body) {
    const tab = only([...root.querySelectorAll('[role="tab"]')].filter(el =>
      visible(el) && normalize(el.getAttribute("aria-label") || el.innerText) === text));
    if (tab) return tab;
    const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const found = [];
    while (nodes.nextNode()) {
      const el = nodes.currentNode.parentElement;
      if (normalize(nodes.currentNode.nodeValue) === text && visible(el) &&
          !el.closest('a, [contenteditable=true], textarea, [disabled]')) found.push(el);
    }
    return only(found);
  }
  function dialog() {
    for (let el = label("上传封面"); el && el !== document.body; el = el.parentElement) {
      if (el.innerText.includes("发布时间")) return null;
      if ((dy ? normalize(el.innerText).includes("设置封面") : label("封面截取", el)) && action(el)) return el;
    }
    return null;
  }
  const action = root => only([...root.querySelectorAll('button,[role="button"]')].filter(el =>
    visible(el) && normalize(el.innerText) === (dy ? "确定" : "完成") && !(el.form && el.type === "submit")));
  const until = async (read, tries = 30) => {
    for (let i = 0; route() && i < tries; i++) {
      const result = read();
      if (result) return result;
      await wait(150);
    }
    return null;
  };
  function editor() {
    if (!route() || dy && location.pathname !== "/creator-micro/content/post/image") return null;
    const text = document.body.innerText;
    const n = dy ? text.match(/已添加\s*(\d+)\s*张图片/) :
      text.match(/(\d+)\s*\/\s*31(?!\d)/) || text.match(/已(?:添加|上传)\s*(\d+)\s*张/);
    return Number(n?.[1]) === count && label("编辑封面");
  }
  const edit = editor();
  if (!edit || label("上传封面")) return "请手动设置封面。";
  edit.click();
  const modal = await until(dialog, 70);
  if (!modal) return "请在编辑封面中选择上传封面。";
  label("上传封面", modal).click();
  const zone = await until(() => {
    const root = dialog();
    return root && (dy ? label("点击上传", root) || label("或直接将文件拖入此区域", root) :
      label("拖拽图片到此或点击上传", root));
  });
  if (!zone) return "请在上传封面区域手动选图。";
  const transfer = new DataTransfer();
  const bytes = parts.map(text => typeof Uint8Array.fromBase64 === "function" ?
    Uint8Array.fromBase64(text) : Uint8Array.from(atob(text), c => c.charCodeAt(0)));
  transfer.items.add(new File(bytes, "cover.jpg", {type:"image/jpeg"}));
  const input = only([...dialog().querySelectorAll('input[type=file]:not([multiple]):not(:disabled)')]
    .filter(el => !el.files.length && !/video/i.test(el.accept)));
  if (input) {
    input.files = transfer.files;
    input.dispatchEvent(new Event("change", {bubbles:true}));
  } else {
    for (const type of ["dragenter", "dragover", "drop"]) {
      zone.dispatchEvent(new DragEvent(type, {bubbles:true, cancelable:true, dataTransfer:transfer}));
    }
  }
  const enabled = button => button && !button.disabled && button.getAttribute("aria-disabled") !== "true";
  // Douyin opens a second crop dialog above the poster editor. Only
  // confirm the platform's default crop after its preview has loaded.
  function cropAction() {
    for (let root = label("裁剪封面"); root && root !== document.body; root = root.parentElement) {
      if (label("上传封面", root) || root.innerText.includes("发布时间")) break;
      const ok = action(root);
      if (enabled(ok) && label("预览", root) && [...root.querySelectorAll("img,canvas")].some(el =>
        visible(el) && (el.naturalWidth || el.width) > 0)) return ok;
    }
    return null;
  }
  if (dy) {
    if (!await until(() => cropAction() || !visible(zone) && label("重新上传"), 75)) {
      return "请在网页核对并完成封面裁剪。";
    }
    await wait(400);
    if (route()) cropAction()?.click();
  }
  const ready = () => {
    const root = dialog();
    if (!root || visible(zone) || label("裁剪封面") || /上传中|上传失败|处理中/.test(root.innerText)) return null;
    const ok = action(root);
    const preview = [...root.querySelectorAll("img,canvas")].some(el => visible(el) &&
      el.getBoundingClientRect().width >= 90 && (el.naturalWidth || el.width) >= 90);
    return preview && enabled(ok) && ok;
  };
  if (!await until(ready, 75)) return "请在网页核对并完成封面裁剪。";
  await wait(450);
  const ok = ready();
  if (!ok) return "请核对封面预览。";
  ok.click();
  if (!await until(() => !label("上传封面") && editor(), 75)) return "请核对封面是否保存。";
  if (!dy && !await until(() => editor() && document.body.innerText.includes("已自定义封面"), 75)) {
    return "请核对封面是否生效。";
  }
  return editor() && !/封面上传失败/.test(document.body.innerText) ? "" : "请核对封面是否生效。";
}
