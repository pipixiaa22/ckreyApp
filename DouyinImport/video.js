"use strict";

const filmSites = {
  douyin: "https://creator.douyin.com/creator-micro/content/upload?default-tab=1",
  kuaishou: "https://cp.kuaishou.com/article/publish/video?tabType=1"
};
const filmBusy = new Set();
const filmDelay = ms => new Promise(resolve => setTimeout(resolve, ms));

async function filmDirectory() {
  const root = await navigator.storage.getDirectory();
  return root.getDirectoryHandle("manga-film-v1", {create:true});
}
async function clearExpiredFilmFiles() {
  const directory = await filmDirectory();
  for await (const [name, handle] of directory.entries()) {
    if (handle.kind !== "file" || !/^Manga-[A-F0-9]{8}\.mp4$/.test(name) || filmBusy.has(name)) continue;
    const file = await handle.getFile();
    if (Date.now() - file.lastModified > 86400000) await directory.removeEntry(name).catch(() => {});
  }
}
chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create("film-cleanup", {periodInMinutes:60});
  clearExpiredFilmFiles().catch(() => {});
});
chrome.runtime.onStartup.addListener(() => {
  chrome.alarms.create("film-cleanup", {periodInMinutes:60});
  clearExpiredFilmFiles().catch(() => {});
});
chrome.alarms.onAlarm.addListener(a => {
  if (a.name === "film-cleanup") clearExpiredFilmFiles().catch(() => {});
});

chrome.runtime.onMessage.addListener((message, sender) => {
  if (sender.id !== chrome.runtime.id || !sender.tab || sender.frameId !== 0 || !sender.documentId ||
      !/^[0-9A-F-]{36}\/[0-9A-F-]{36}$/.test(message?.film)) return;
  const site = Object.keys(filmSites).find(id => sender.url === filmSites[id] + "#mange-film-" + message.film);
  if (site) importFilm(site, sender.tab.id, sender.documentId, message.film);
});

// This small check may run on the post-upload editor after a full navigation.
// An occupied editor alone is never a receipt for the current ticket.
function filmReceipt(site, name, duration) {
  const dy = site === "douyin";
  if (!document.body || location.origin !== (dy ? "https://creator.douyin.com" : "https://cp.kuaishou.com")) return "wrong";
  const text = document.body.innerText;
  if (/上传失败|转码失败|不支持该视频|视频格式错误|文件过大|上传异常/.test(text)) return "failed";
  if (/扫码登录|登录后上传/.test(text)) return "login";
  if (/正在上传|上传中|已上传\s*\d+%/.test(text)) {
    return "网页上传中 " + (text.match(/\d{1,3}(?:\.\d+)?\s*%/)?.[0] || "");
  }
  if (/转码中|处理中|正在处理|视频解析中/.test(text)) return "平台处理中";
  const editing = dy ? location.pathname.startsWith("/creator-micro/content/post") :
    location.pathname.startsWith("/article/publish/");
  const fileMatched = text.includes(name) || [...document.querySelectorAll("video")].some(video =>
    (video.readyState > 0 && Number.isFinite(video.duration) &&
    Math.abs(video.duration - duration) < 0.25 && video.getClientRects().length > 0));
  const complete = /上传成功|上传完成|重新上传|更换视频|删除视频|视频封面|设置封面/.test(text);
  const details = /作品描述|添加描述|填写标题|视频标题|作品标题|添加标题|编辑封面|封面设置/.test(text) ||
    !!document.querySelector('textarea, [contenteditable="true"]');
  if (editing && fileMatched && complete && details) return "done";
  return "等待编辑页确认";
}

// A single, numbered chunk is outstanding. Hashes of individual chunks are
// folded in order just like the native host, so the file is never read as
// one ArrayBuffer, even during verification.
async function receiveFilm(request, directory, meta) {
  const handle = await directory.getFileHandle(meta.name, {create:true});
  const writer = await handle.createWritable({keepExistingData:false});
  const digests = [];
  let size = 0, index = 0;
  try {
    while (size < meta.size) {
      const part = await request("next/" + index);
      if (part.index !== index || typeof part.bytes !== "string") throw Error("视频分块顺序错误。");
      const bytes = decodeBytes(part.bytes);
      if (bytes.length < 1 || bytes.length > 524288 || size + bytes.length > meta.size) throw Error("视频分块大小错误。");
      await writer.write(bytes);
      digests.push(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes)));
      index++;
      size += bytes.length;
      if (part.last !== (size === meta.size)) throw Error("成片长度不符。");
    }
    await writer.close();
  } catch (error) {
    await writer.abort().catch(() => {});
    throw error;
  }
  await verifyFilm(request, digests, size);
  const file = await handle.getFile();
  if (file.size !== size) throw Error("文件校验失败。");
  return file.type === "video/mp4" ? file : new File([file], meta.name, {type:"video/mp4"});
}

// JSON-only extension messaging cannot transport a File. Forward one
// numbered chunk at a time to the original isolated world. Only its digest
// and length come back; the host verifies them before delivery is authorized.
async function receiveJSONFilm(request, tell, meta, isClosed, reason) {
  let index = 0, size = 0;
  const digests = [];
  while (size < meta.size) {
    const part = await request("next/" + index);
    if (part.index !== index || typeof part.bytes !== "string" || part.bytes.length > 699052)
      throw Error("视频分块顺序或大小错误。");
    const receipt = await tell("part", {meta, part});
    if (receipt?.error) throw Error(reason(receipt.error));
    if (isClosed() || receipt?.index !== index || !Number.isSafeInteger(receipt.length) ||
        receipt.length < 1 || receipt.length > 524288 || typeof receipt.digest !== "string")
      throw Error("浏览器未确认视频分块。");
    const digest = decodeBytes(receipt.digest);
    if (digest.length !== 32) throw Error("分块校验失败。");
    digests.push(digest);
    size += receipt.length;
    ++index;
    if (size > meta.size || part.last !== (size === meta.size)) throw Error("成片长度不符。");
  }
  await verifyFilm(request, digests, size);
}

async function verifyFilm(request, digests, size) {
  const hashes = new Uint8Array(digests.length * 32);
  digests.forEach((digest, i) => hashes.set(digest, i * 32));
  const digest = encodeBytes(new Uint8Array(await crypto.subtle.digest("SHA-256", hashes)));
  if (!(await request("verify/" + size + "/" + digest)).send) throw Error("文件校验失败。");
}

async function importFilm(site, tabId, documentId, film) {
  const port = chrome.runtime.connectNative("local.mangastudio.film");
  let pending, closed = false, directory, name, sent = false, complete = false, json = false;
  port.onDisconnect.addListener(() => {
    closed = true;
    pending?.reject(Error(chrome.runtime.lastError?.message || "漫格已断开。"));
    void chrome.runtime.lastError;
  });
  port.onMessage.addListener(reply => { pending?.resolve(reply); pending = undefined; });
  function request(command) {
    return new Promise((resolve, reject) => {
      if (closed) return reject(Error("漫格已断开。"));
      pending = {resolve, reject};
      port.postMessage(command);
    });
  }
  const tell = (action, data) => chrome.tabs.sendMessage(tabId, {film, action, ...data}, {documentId});
  const reason = code => ({
    login:"请先登录创作者账号。", changed:"当前账号已变更，已停止交接。",
    occupied:"已有文件或草稿，请检查上传页。", ambiguous:"检测到多个视频入口，请手动选择。",
    duration:"视频超出当前页面时长限制。", resolution:"视频分辨率未达到当前页面要求。",
    size:"成片超过平台当前大小限制。", format:"平台不支持当前视频规格。",
    invalid:"浏览器未收到完整视频，请重新加载漫格扩展。",
    failed:"平台报告上传失败，请检查创作者页面。"
  })[code] || "未找到可用的视频上传入口，请检查登录状态或手动上传。";
  try {
    const meta = await request("film/" + site + "/" + film);
    if (meta.protocolVersion !== 1 || meta.kind !== "video") throw Error("请更新漫格和浏览器扩展。");
    let state = "waiting";
    for (let i = 0; i < 54 && state === "waiting"; i++) {
      await filmDelay(700);
      state = await tell("probe", {meta, probe:new File([], "probe.mp4")});
    }
    json = state === "json";
    if (!json && state !== "ok") throw Error(reason(state));
    let reply = await request("ready/1");
    while (reply.waiting) {
      await filmDelay(650);
      reply = await request("poll");
    }
    if (!Number.isSafeInteger(reply.size) || reply.size <= 0 || !/^Manga-[0-9A-F]{8}\.mp4$/.test(reply.name))
      throw Error("导出信息无效。");
    Object.assign(meta, reply);
    if (!json) {
      directory = await filmDirectory();
      const quota = await navigator.storage.estimate();
      if (quota.quota - quota.usage < meta.size + 1048576) throw Error("浏览器暂存空间不足，请先保存后手动上传。");
    }
    if (filmBusy.has(meta.name)) throw Error("视频文件正在使用。");
    name = meta.name;
    filmBusy.add(name);
    let file;
    if (json) await receiveJSONFilm(request, tell, meta, () => closed, reason);
    else file = await receiveFilm(request, directory, meta);
    const result = await tell("deliver", {meta, file});
    if (result !== "sent") throw Error(reason(result));
    sent = true;
    let last = "", changed = Date.now();
    for (;;) {
      await filmDelay(1000);
      const [check] = await chrome.scripting.executeScript({target:{tabId},func:filmReceipt,args:[site,name,meta.duration]});
      const status = check?.result;
      if (status === "done") { complete = true; port.postMessage("done"); break; }
      if (status === "failed") { complete = true; throw Error(reason(status)); }
      if (["login", "wrong"].includes(status)) throw Error(reason(status));
      if (status !== last) { last = status; changed = Date.now(); }
      if (Date.now() - changed > (status === "平台处理中" ? 1200000 : 300000))
        throw Error("等待超时，结果未知。请先到网页核对，避免重复上传。");
      if (!(await request("status/" + status)).active) throw Error("漫格已取消交接。");
    }
  } catch (error) {
    if (!closed) port.postMessage("error/" + String(error.message).slice(0, 160));
  } finally {
    if (json && name && !sent) await tell("discard", {}).catch(() => {});
    if (directory && name) {
      // An editor can still be reading a File after the tab stopped replying.
      // Retain that one until expiry, never drop a file from an active upload.
      if (complete || !sent) await directory.removeEntry(name).catch(() => {});
    }
    if (name) filmBusy.delete(name);
  }
}
