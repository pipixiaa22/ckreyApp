"use strict";
importScripts("base64.js", "upload.js", "video.js");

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
  const port = chrome.runtime.connectNative("local.mangastudio.creator");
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
    const {count, ext} = await request(site + "/" + ticket);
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
    await upload(site, tabId, count, chunks());
    port.postMessage("done");
  } catch (error) {
    if (!closed) port.postMessage("error/" + error.message.slice(0, 160));
  }
  // The host exits after receiving the terminal message.
}
