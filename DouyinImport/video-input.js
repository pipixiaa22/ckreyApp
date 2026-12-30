"use strict";

// Isolated-world receiver. Only the original top-level document may accept
// one video. The File never travels through a page window or a DOM message.
(() => {
  const prefix = "#mange-film-";
  if (!location.hash.startsWith(prefix) || window !== window.top) return;
  const ticket = location.hash.slice(prefix.length);
  const originalPath = location.pathname;
  const dy = location.origin === "https://creator.douyin.com";
  const kw = location.origin === "https://cp.kuaishou.com";
  if (!(dy || kw) || !/^[0-9A-F-]{36}\/[0-9A-F-]{36}$/.test(ticket)) return;

  let picker, owner, delivered = false, maximum = Infinity;
  const account = () => document.querySelector('[data-testid="user-name"], [class*="user-name"], [class*="nickName"], [class*="nickname"]')
    ?.textContent?.trim() || "";
  function checkInput(meta) {
    if (!document.body || document.readyState === "loading") return "waiting";
    const text = document.body.innerText;
    if (location.pathname !== originalPath || /扫码登录|请先登录|登录后上传|切换账号登录/.test(text)) return "login";
    if (owner && owner !== account()) return "changed";
    if (/继续编辑草稿|恢复上次编辑|重新上传视频|删除视频|视频上传中/.test(text)) return "occupied";
    if (!/上传\s*视频|视频上传|拖拽视频|选择视频|将视频拖/.test(text)) return "waiting";
    const candidates = [...document.querySelectorAll('input[type="file"]:not(:disabled)')]
      .filter(e => /video\/(mp4|\*)|\.mp4/i.test(e.accept) && !/image\/|\.png|\.jpe?g/i.test(e.accept));
    if (candidates.length > 1) return "ambiguous";
    let input = candidates[0];
    if (!input && kw) {
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const el = walker.currentNode.parentElement;
        if (/拖拽视频到此|将视频拖拽到此|拖动视频至此/.test(walker.currentNode.nodeValue) && el.getClientRects().length) {
          input = el;
          break;
        }
      }
    }
    if (!input) return "waiting";
    if (input.files?.length || (picker && picker !== input)) return "occupied";
    if (meta.fps !== 30 || meta.width % 2 || meta.height % 2 || meta.duration <= 0) return "format";
    const limit = text.match(/(?:视频大小|单个视频|文件大小|不超过|最大支持|最大|支持投稿)[^。\n]{0,22}?(\d+(?:\.\d+)?)\s*(GB|MB|G|M)(?![a-z])/i);
    if (limit) maximum = Number(limit[1]) * (/g/i.test(limit[2]) ? 1e9 : 1e6);
    const duration = text.match(/(?:视频时长|时长不超过|最长支持|支持投稿|支持时长)[^。\n]{0,10}?(\d+)\s*(分钟|秒|小时)/);
    if (duration && meta.duration > Number(duration[1]) * ({"分钟":60,"秒":1,"小时":3600})[duration[2]]) return "duration";
    if (meta.size && meta.size > maximum) return "size";
    const min = text.match(/分辨率(?:不低于|至少)\s*(\d{3,4})\s*[pP]/);
    if (min && Math.min(meta.width, meta.height) < Number(min[1])) return "resolution";
    picker = input;
    owner = account();
    return "ok";
  }

  chrome.runtime.onMessage.addListener((msg, sender, reply) => {
    if (sender.id !== chrome.runtime.id || msg?.film !== ticket || delivered) return;
    if (msg.action === "probe") {
      if (!(msg.probe instanceof File)) { reply("legacy"); return; }
      reply(checkInput(msg.meta));
    } else if (msg.action === "deliver") {
      if (!picker || !(msg.file instanceof File) || msg.file.type !== "video/mp4" || msg.file.size !== msg.meta.size) {
        reply("invalid");
        return;
      }
      const status = checkInput(msg.meta);
      if (status !== "ok") { reply(status); return; }
      delivered = true;
      const data = new DataTransfer();
      data.items.add(msg.file);
      if (picker instanceof HTMLInputElement) {
        picker.files = data.files;
        picker.dispatchEvent(new Event("input", {bubbles:true}));
        picker.dispatchEvent(new Event("change", {bubbles:true}));
      } else {
        for (const type of ["dragenter", "dragover", "drop"]) {
          picker.dispatchEvent(new DragEvent(type, {bubbles:true, cancelable:true, dataTransfer:data}));
        }
      }
      reply("sent");
    }
  });
})();
