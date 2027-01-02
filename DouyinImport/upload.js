"use strict";

const sites = {
  douyin: {
    url: "https://creator.douyin.com/creator-micro/content/upload?default-tab=3",
    maxCount: 35, maxMB: 50
  },
  kuaishou: {
    url: "https://cp.kuaishou.com/article/publish/video?tabType=2",
    maxCount: 31, maxMB: 15
  }
};

// Serialized by chrome.scripting into the isolated world of one specific tab.
// Only the empty image input or the dedicated picture drop zone receives files.
function transfer(site, command, data) {
  const dy = site === "douyin";
  const origin = dy ? "https://creator.douyin.com" : "https://cp.kuaishou.com";
  if (location.origin !== origin || !document.body) return "wrong";
  const text = document.body.innerText;
  if (command === "check") {
    if (/上传失败|上传出错|上传异常|上传图片失败/.test(text)) return "failed";
    if (dy) {
      const count = text.match(/已添加\s*(\d+)\s*张图片/);
      if (location.pathname === "/creator-micro/content/post/image" && count) return Number(count[1]);
    } else if (location.pathname.startsWith("/article/publish/")) {
      if (text.includes("拖拽图片到此")) return "empty";
      if (/正在上传|上传中/.test(text)) return "waiting";
      const count = text.match(/(\d+)\s*\/\s*31(?!\d)/) || text.match(/已(?:添加|上传)\s*(\d+)\s*张/);
      if (count) return Number(count[1]);
    }
    return "waiting";
  }
  const params = new URLSearchParams(location.search);
  if (dy ? location.pathname !== "/creator-micro/content/upload" || params.get("default-tab") !== "3"
         : location.pathname !== "/article/publish/video" || params.get("tabType") !== "2") return "wrong";
  if (!(dy ? /上传\s*图文/ : /拖拽图片到此|上传\s*图片/).test(text)) return "waiting";
  let input;
  if (dy) {
    const candidates = [...document.querySelectorAll('input[type=file][multiple]:not(:disabled)')]
      .filter(el => /image\/(png|jpeg|\*)|\.png/i.test(el.accept) && !/video/i.test(el.accept));
    if (candidates.length !== 1) return "waiting";
    input = candidates[0];
    if (input.files.length) return "occupied";
  } else {
    // A restored draft may briefly coexist with the empty drop zone.
    if (/[1-9]\d*\s*\/\s*31(?!\d)|已自定义封面|清空并重新上传/.test(text)) return "occupied";
    // Kuaishou mounts its picker on demand. Use its visible image drop zone.
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode;
      if (node.nodeValue.includes("拖拽图片到此") && node.parentElement.getClientRects().length) {
        input = node.parentElement;
        break;
      }
    }
    if (!input) return "waiting";
  }
  if (command === "ready") return document.hidden ? "background" : "foreground";
  if (command === "start") globalThis.mangeBatch = {parts:[], files:new DataTransfer(), input};
  const batch = globalThis.mangeBatch;
  if (!batch || input !== batch.input) return "lost";
  if (command === "chunk") {
    // transfer() is serialized alone and has no access to worker helpers.
    if (typeof Uint8Array.fromBase64 === "function") {
      batch.parts.push(Uint8Array.fromBase64(data.bytes));
    } else {
      const binary = atob(data.bytes);
      const bytes = new Uint8Array(binary.length);
      for (let i = 0; i < binary.length; ++i) bytes[i] = binary.charCodeAt(i);
      batch.parts.push(bytes);
    }
    if (data.last) {
      batch.files.items.add(new File(batch.parts, data.name, {type:data.type}));
      batch.parts = [];
    }
  }
  if (command === "send") {
    if (batch.files.files.length !== data || batch.parts.length) return "lost";
    delete globalThis.mangeBatch;
    if (dy) {
      input.files = batch.files.files;
      input.dispatchEvent(new Event("change", {bubbles:true}));
    } else {
      for (const type of ["dragenter", "dragover", "drop"]) {
        input.dispatchEvent(new DragEvent(type, {bubbles:true, cancelable:true, dataTransfer:batch.files}));
      }
    }
  }
  return "ok";
}

async function upload(site, tabId, count, chunks, show = () => {}) {
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
  let documentId;
  async function call(command, data = null) {
    const [reply] = await chrome.scripting.executeScript({target:{tabId},func:transfer,args:[site,command,data]});
    if (command === "check") documentId = reply.documentId;
    return reply.result;
  }
  async function step(command, data) {
    if (await call(command,data) !== "ok") throw Error("上传控件已变化，请检查创作页面。");
  }
  let state;
  for (let i = 0; i < 45; i++) {
    await wait(750);
    state = await call("ready").catch(() => "waiting");
    if (state === "background" || state === "foreground") break;
  }
  if (state !== "background" && state !== "foreground") {
    throw Error("未找到空白的图文上传区，请检查登录状态、已有草稿和扩展权限。");
  }
  if (site === "kuaishou") {
    // Allow asynchronous draft restoration to settle before handing over files.
    await wait(1500);
    const fresh = await call("ready");
    if (!["background", "foreground"].includes(fresh)) {
      throw Error("快手上传区已变化，请先检查是否恢复了已有草稿。");
    }
  }
  let background = state === "background";
  await step("start");
  for await (const part of chunks) await step("chunk", part);
  background = (await call("ready")) === "background" && background;
  await step("send", count);
  show("正在上传并核对图片数量…");
  for (let i = 0; i < 120; i++) {
    await wait(1000);
    const actual = await call("check").catch(() => "waiting");
    background = background && !(await chrome.tabs.get(tabId)).active;
    if (actual === "empty" && i >= 12) throw Error("快手尚未接收图片，请检查图文上传区。");
    if (actual === "failed") throw Error("平台提示上传失败，请检查编辑页。");
    if (typeof actual === "number" && actual > count) {
      throw Error("网页图片多于本次导出，已停止填写。请检查是否恢复了已有草稿，避免重复导入。");
    }
    if (actual === count) {
      show((background ? "后台导入完成" : "导入完成") + "，编辑页已添加 " + count + " 张图片。请核对顺序，尚未发布。");
      return documentId;
    }
  }
  throw Error("未能确认全部上传，请先检查创作页面，避免重复上传。");
}
