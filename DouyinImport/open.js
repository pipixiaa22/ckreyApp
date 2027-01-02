"use strict";
importScripts("base64.js", "upload.js", "post.js", "cover.js", "video.js");

// A running unpacked worker keeps its old manifest after the desktop app
// replaces the directory. Refresh only when both sites and the manual picker
// are idle, after the host has consumed the last message.
let activePorts = 0;
async function refreshIfIdle() {
  if (activePorts) return;
  try {
    const response = await fetch(chrome.runtime.getURL("manifest.json"), {cache:"no-store"});
    const disk = await response.json();
    const loaded = chrome.runtime.getManifest();
    if (!response.ok || disk.key !== loaded.key || disk.version === loaded.version) return;
    const pages = await self.clients.matchAll({type:"window", includeUncontrolled:true});
    if (!activePorts && !pages.length) chrome.runtime.reload();
  } catch {
    // The next idle check will retry if the directory was being replaced.
  }
}
chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === "film-cleanup") refreshIfIdle();
});

function connectStudio(name) {
  const port = chrome.runtime.connectNative(name);
  activePorts++;
  port.onDisconnect.addListener(() => {
    if (--activePorts === 0) setTimeout(refreshIfIdle, 1000);
  });
  return port;
}

chrome.action.onClicked.addListener(() => {
  chrome.tabs.create({url: chrome.runtime.getURL("import.html")});
});

// Keep the native port open while Chrome loads the editor. Pull one chunk
// at a time so the worker never has to buffer the entire publication.
chrome.runtime.onMessage.addListener((message, sender) => {
  if (sender.id !== chrome.runtime.id || !sender.tab || sender.frameId !== 0 ||
      !/^[0-9A-F-]{36}$/.test(message?.ticket)) return;
  const site = Object.keys(sites).find(id => sender.url === sites[id].url + "#mange-" + message.ticket);
  if (site) importTicket(site, sender.tab.id, message.ticket);
});

async function importTicket(site, tabId, ticket) {
  const port = connectStudio("local.mangastudio.creator");
  let pending, closed = false;
  port.onDisconnect.addListener(() => {
    closed = true;
    const reason = chrome.runtime.lastError?.message;
    pending?.reject(Error(reason || "漫格已断开连接。"));
  });
  port.onMessage.addListener(reply => {
    pending?.resolve(reply);
    pending = undefined;
  });
  function request(command) {
    return new Promise((resolve, reject) => {
      if (closed) return reject(Error("漫格已断开连接。"));
      pending = {resolve, reject};
      port.postMessage(command);
    });
  }
  try {
    const {count, ext, hasPost} = await request(site + "/" + ticket);
    const type = {png:"image/png", jpg:"image/jpeg", webp:"image/webp"}[ext];
    if (!type || !Number.isInteger(count) || count < 1 || count > sites[site].maxCount) {
      throw Error("请检查导出格式和图片数量。");
    }
    async function* chunks() {
      for (let i = 1; i <= count; i++) {
        const name = String(i).padStart(2, "0") + "." + ext;
        let part;
        do {
          part = await request("next");
          yield {...part, type, name};
        } while (!part.last);
      }
      if (!(await request("send")).send) throw Error("漫格已取消导出。");
    }
    const documentId = await upload(site, tabId, count, chunks());
    if (!hasPost) return port.postMessage("done");
    // The host releases the text only while this job is still active. A
    // navigation after the image receipt must not redirect it to a new draft.
    const {post, hasCover} = await request("post");
    let note = "请在网页核对作品描述和发布时间。";
    try {
      if (documentId && post && !closed) {
        const [reply] = await chrome.scripting.executeScript({
          target:{tabId, documentIds:[documentId]}, func:fillPost, args:[site, count, post]
        });
        if (typeof reply?.result === "string") note = reply.result;
      }
    } catch { /* The images already arrived. Never retry the upload. */ }
    if (hasCover && !closed) {
      let warning = "请在网页手动设置封面。";
      try {
        const parts = [];
        let part;
        do {
          part = await request("cover");
          parts.push(part.bytes);
        } while (!part.last);
        if (documentId && !closed) {
          const [reply] = await chrome.scripting.executeScript({
            target:{tabId, documentIds:[documentId]}, func:fillCover, args:[site, count, parts]
          });
          if (typeof reply?.result === "string") warning = reply.result;
        }
      } catch { /* Keep the image receipt even if the cover cannot be confirmed. */ }
      if (!warning && !note && !closed && (post.title || post.text || post.scheduledAt != null)) {
        // The poster editor may have remounted the form. Verify without rewriting it.
        note = "请核对封面保存后的发布信息。";
        try {
          const [reply] = await chrome.scripting.executeScript({
            target:{tabId, documentIds:[documentId]}, func:fillPost, args:[site, count, post, true]
          });
          if (typeof reply?.result === "string") note = reply.result;
        } catch { /* The editor moved after saving the cover. */ }
      }
      note += warning;
    }
    if (!closed) port.postMessage(note ? "manual/" + note : "filled");
  } catch (error) {
    if (!closed) port.postMessage("error/" + error.message.slice(0, 160));
  }
  // The host exits after receiving the terminal message.
}
