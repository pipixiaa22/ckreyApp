// Run only against a fresh Chrome for Testing profile, with all page
// navigation intercepted locally. This test never signs in or publishes.
import fs from "node:fs/promises";
import path from "node:path";
import {execFileSync} from "node:child_process";
import {createHash, randomUUID} from "node:crypto";
import assert from "node:assert/strict";
import {pathToFileURL} from "node:url";

// Use independent extension installs. The JSON run also removes the
// structured-clone manifest key, exercising older extension messaging.
const variant = process.env.FILM_BROWSER_MODE;
if (!variant) {
  for (const mode of ["native", "base64", "json"]) {
    execFileSync(process.execPath, [process.argv[1]], {
      env:{...process.env, FILM_BROWSER_MODE:mode}, stdio:"inherit"
    });
  }
  process.exit(0);
}
// Optional legacy mode runs an actual pre-148 binary and the unmodified extension.
assert.ok(["native", "base64", "json", "legacy"].includes(variant));

const tools = path.resolve(process.env.FILM_BROWSER_DIR || ".build/film-dev/browser");
const {default: puppeteer} = await import(pathToFileURL(path.join(tools, "node_modules/puppeteer-core/lib/puppeteer/puppeteer-core.js")));
const scratch = await fs.mkdtemp(path.resolve(".build/chrome-video-"));
const userDataDir = path.join(scratch, "Profile");
const executablePath = path.join(tools, "chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing");
const app = path.join(scratch, "漫格.app/Contents");
await fs.cp(path.resolve(".build/Build/Products/Debug/漫格.app/Contents"), app, {recursive:true});
// The extension survives moving or replacing the app bundle.
const extension = path.join(scratch, "Application Support/MangaStudio/BrowserExtension/DouyinImport");
await fs.cp(path.join(app, "Resources/DouyinImport"), extension, {recursive:true});
if (variant === "base64" || variant === "json") {
  const helpers = path.join(extension,"base64.js");
  await fs.writeFile(helpers, "delete Uint8Array.fromBase64; delete Uint8Array.prototype.toBase64;\n" +
    await fs.readFile(helpers,"utf8"));
}
if (variant === "json") {
  const file = path.join(extension,"manifest.json");
  const manifest = JSON.parse(await fs.readFile(file,"utf8"));
  delete manifest.message_serialization;
  await fs.writeFile(file, JSON.stringify(manifest));
}
const manifest = JSON.parse(await fs.readFile(path.join(extension, "manifest.json"), "utf8"));
const extensionID = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex").slice(0, 32)
  .replace(/[0-9a-f]/g, n => "abcdefghijklmnop"[parseInt(n, 16)]);
assert.equal(extensionID, "fmbpemildnomkandbglmfnkhlomkbfgb");
const hosts = path.join(userDataDir, "NativeMessagingHosts");
await fs.mkdir(hosts, {recursive:true});
const host = {name:"local.mangastudio.film", description:"isolated video check",
  path:path.join(app,"MacOS/漫格"), type:"stdio",allowed_origins:["chrome-extension://" + extensionID + "/"]};
await fs.writeFile(path.join(hosts, host.name + ".json"), JSON.stringify(host));
const imageHost = {...host, name:"local.mangastudio.creator"};
await fs.writeFile(path.join(hosts, imageHost.name + ".json"), JSON.stringify(imageHost));
const browser = await puppeteer.launch({
  executablePath, userDataDir, headless:true, enableExtensions:variant === "legacy" ? true : [extension], pipe:true,
  env:{...process.env, MANGA_STUDIO_TEST_ROOT:scratch},
  args:[...(variant === "legacy" ? ["--disable-extensions-except="+extension, "--load-extension="+extension] : []),
        "--disable-background-networking", "--no-first-run", "--no-default-browser-check",
        "--host-resolver-rules=MAP * ~NOTFOUND", "--disable-component-update", "--disable-sync"]
}).catch(async error => {
  if (!process.env.FILM_KEEP_PROFILE) await fs.rm(scratch,{recursive:true,force:true});
  throw error;
});
const inspect = await browser.target().createCDPSession();
const wait = ms => new Promise(resolve => setTimeout(resolve,ms));
const read = async url => { try { return await fs.readFile(url, "utf8"); } catch { return ""; } };
const pageHTML = (site, mode) => '<html><body>上传视频 / 选择视频 <input id="pick" type=file accept="video/mp4">' +
  ({occupied:"继续编辑草稿",login:"请先登录",limit:"支持时长 5 秒以内"}[mode] || "") +
  '<span class="user-name">本地测试账号</span><main></main><script>' +
  'const input = document.querySelector("input"); let received=0; input.addEventListener("change",async()=>{' +
  'const file = input.files[0]; received++; window.result = [file.name, file.size, file.type, await file.slice(0,4).text(),await file.slice(-4).text()];' +
  (mode === "fail" ? 'document.querySelector("main").textContent="上传失败";' :
  (site === "douyin" ? 'history.pushState({}, "", "/creator-micro/content/post/video");' : '') +
  'document.querySelector("main").textContent = "上传成功 添加作品描述 视频封面 " + file.name;') +
  '});</script></body></html>';
const tick = () => performance.now();
const uuid = () => randomUUID().toUpperCase();
const instant = () => Date.now() / 1000 - 978307200;
const allSizes = (process.env.FILM_SIZES || "50,500,1000").split(",").map(Number);
let worker;
let rendererFloor = new Map();
function diskKiB() {
  // Chrome atomically rotates temporary preferences while du walks the profile.
  for (let attempt = 0; ; ++attempt) {
    try {
      return Number(execFileSync("/usr/bin/du", ["-sk",userDataDir],
        {encoding:"utf8", stdio:"pipe", env:{...process.env, LC_ALL:"C"}}).split(/\s/)[0]);
    } catch (error) {
      if (attempt >= 2 || !error.stderr?.includes("No such file or directory")) throw error;
    }
  }
}

function draftForm(dy, occupied) {
  return '<form id="draft" hidden onsubmit="window.published=true;return false"><section>作品描述' +
    (dy ? '<input id="title" placeholder="添加作品标题"><div class="zone-container" contenteditable="true" id="desc"></div>' :
      '<textarea id="desc" placeholder="添加合适的话题和描述，作品更容易获得推荐～"></textarea>') +
    '</section><section>发布时间<label><input name=timing type=radio checked>立即发布</label>' +
    (dy ? '<div><input type="checkbox" id="scheduled"><span>定时发布</span></div>' :
      '<label class="ant-radio-wrapper"><input name=timing type=radio id="scheduled">定时发布</label>') +
    '<input hidden id="when" class="' + (dy ? "semi-input" : "ant-calendar-input") +
    '" placeholder="' + (dy ? "日期和时间" : "选择日期时间") + '"></section>' +
    '<input id="other" placeholder="搜索音乐"><button onclick="window.published=true">发布</button></form>' +
    '<script>const input=document.querySelector("#when"), choice=document.querySelector("#scheduled");' +
    'window.published=false;window.committed="";choice.addEventListener("change",()=>input.hidden=false);' +
    'input.onkeydown=e=>{if(e.key==="Enter")window.committed=input.value};input.onblur=()=>input.value=window.committed;' +
    (occupied ? 'if (desc.isContentEditable) desc.innerText="已有描述";else desc.value="已有描述";' : '') +
    '</script>';
}

// Mirror only the controls the extension uses. The readonly picker discards
// unconfirmed changes; the two confirmation buttons outside it are decoys.
function coverForm(dy, scheduledAt) {
  const stamp = new Date(scheduledAt * 1000);
  const [day, time] = new Date(+stamp - stamp.getTimezoneOffset()*60000).toISOString().slice(0,16).split("T");
  const picker = dy ? "" : `
    <div class="ant-picker-dropdown" id="calendar" hidden>
      <table><tr><td title="${day}" onclick="window.datePicked=true"><div>1</div></td></tr></table>
      ${time.split(":").map((part,i) => `<ul class="ant-picker-time-panel-column">
        <li onclick="window.selectedTime[${i}]=this.innerText"><div>${part}</div></li></ul>`).join("")}
      <button type="button" onclick="if(window.datePicked)input.value=window.committed='${day} '+selectedTime.join(':');calendar.hidden=true">确定</button>
    </div>
    <script>
      window.selectedTime=["00","00"];input.readOnly=true;
      choice.onchange=()=>{input.value="2027-01-01 01:00";calendar.hidden=false};
      input.onclick=()=>calendar.hidden=false;
    </script>`;
  return picker + `
    <button onclick="window.published=true">确定</button>
    <button onclick="window.published=true">完成</button>
    <button id="editCover">编辑封面</button><span id="coverState">已使用默认封面</span>
    <section id="poster" hidden>
      <span>${dy ? "设置封面" : "封面截取"}</span>
      <button role="tab" onclick="uploadArea.hidden=false">上传封面</button>
      <div id="uploadArea" hidden><span>${dy ? "点击上传" : "拖拽图片到此或点击上传"}</span>
        <input type="file" accept="image/jpeg" id="coverInput"></div>
      <canvas hidden id="previewCover"></canvas>
      <button id="saveCover">${dy ? "确定" : "完成"}</button>
    </section>
    <section id="cropCover" hidden><span>裁剪封面</span><span>预览</span><canvas></canvas>
      <button onclick="cropCover.hidden=true;previewCover.hidden=false">确定</button></section>
    <script>
      editCover.onclick=()=>{
        if (${dy}) history.pushState({}, "", "/creator-micro/content/publish/poster/");
        poster.hidden=false;
      };
      coverInput.onchange=()=>{
        uploadArea.hidden=true;
        if (${dy}) cropCover.hidden=false;
        else previewCover.hidden=false;
      };
      saveCover.onclick=()=>{
        if(previewCover.hidden || !cropCover.hidden) return;
        if (${dy}) history.pushState({}, "", "/creator-micro/content/post/image");
        poster.hidden=true;
        setTimeout(()=>coverState.textContent="已自定义封面",600);
      };
    </script>`;
}

// Exercise the real document_start scripts and both native ports together.
// Only local synthetic upload controls see the bundled test images.
async function testImageHandoff(upgrade, mode = "empty") {
  const scheduledAt = Math.floor(Date.now()/60000 + 180)*60;
  const title = "试读第 1 话";
  const text = "#原创剧情 #二次元漫画 ";
  const occupied = mode === "occupied";
  const id = uuid(), root = path.join(scratch, "CreatorExports", id);
  await fs.mkdir(root, {recursive:true, mode:0o700});
  for (let i = 1; i <= 4; i++) {
    await fs.copyFile(path.join(extension, "sample/0" + ((i-1)%3+1) + ".png"), path.join(root, i + ".png"));
  }
  const hasCover = mode === "cover";
  if (hasCover) await fs.copyFile(path.join(extension, "sample/03.png"), path.join(root, "cover.jpg"));
  const pages = await Promise.all(["douyin","kuaishou"].map(async site => {
    const folder = path.join(root, site);
    await fs.mkdir(folder);
    const dy = site === "douyin";
    const post = mode === "empty" ? undefined : {title:dy ? title : "", text:dy ? text : title + "\n" + text, scheduledAt};
    await fs.writeFile(path.join(folder, "ready"), JSON.stringify({platform:site, count:4, ext:"png", expires:instant()+30, post, hasCover}));
    const dest = dy ? "https://creator.douyin.com/creator-micro/content/upload?default-tab=3" :
      "https://cp.kuaishou.com/article/publish/video?tabType=2";
    const body = '<body><main>' + (dy ? '上传图文<input type=file accept="image/png" multiple>' : '拖拽图片到此') +
      '</main>' + draftForm(dy, occupied) + (hasCover ? coverForm(dy, scheduledAt) : '') + '<script>const zone=document.querySelector("main");window.batches=[];zone.addEventListener("' + (dy ? 'change' : 'drop') + '",e=>{' +
      'const names=Array.from((e.dataTransfer||e.target).files,f=>f.name);batches.push(names);' +
      (dy ? 'history.pushState({},"","/creator-micro/content/post/image");zone.innerText="已添加 "+names.length+" 张图片"' :
        'zone.innerText=names.length+" / 31"') + ';draft.hidden=false})</script></body>';
    const page = await browser.newPage();
    await page.setRequestInterception(true);
    page.on("request", r => r.url().split("#")[0] === dest ?
      r.respond({contentType:"text/html; charset=utf-8",body}) : r.abort());
    await page.goto(dest + "#mange-" + id);
    return {page, folder, dy};
  }));
  if (upgrade) {
    const staged = extension + ".next";
    await fs.cp(extension, staged, {recursive:true});
    await fs.writeFile(path.join(staged,"manifest.json"), JSON.stringify({...manifest,version:"90.0.0"}));
    await fs.rename(extension, extension + ".old");
    await fs.rename(staged, extension);
  }
  for (const {page, folder, dy} of pages) {
    const result = path.join(folder, "result");
    for (let i = 0; i < (hasCover ? 450 : 100) && !await read(result); ++i) await wait(100);
    assert.ok(await read(result), "missing image receipt: " + folder);
    const state = await page.evaluate(() => ({
      // Chromium represents the terminal space of contenteditable as NBSP.
      text:desc.isContentEditable ? desc.innerText.replace(/\u00a0$/, " ") : desc.value,
      scheduled:scheduled.checked, time:window.committed,
      title:document.querySelector("#title")?.value || "", published:window.published, other:other.value
    }));
    const stamp = new Date(scheduledAt*1000);
    const local = new Date(stamp.getTime()-stamp.getTimezoneOffset()*60000).toISOString().slice(0,16).replace("T"," ");
    assert.deepEqual(state, {
      text:occupied ? "已有描述" : mode === "empty" ? "" : dy ? text : title + "\n" + text, scheduled:mode !== "empty",
      time:mode === "empty" ? "" : local + (dy || hasCover ? "" : ":00"), title:dy && mode !== "empty" ? title : "",
      published:false, other:""
    }, (dy ? "抖音" : "快手") + " " + await read(result) + " " + JSON.stringify(state));
    if (hasCover) {
      assert.equal(await read(result), "ok", folder);
      await page.waitForFunction(() => coverState.innerText === "已自定义封面", {timeout:2000});
      const cover = await page.evaluate(() => [coverState.innerText,coverInput.files[0]?.size]);
      assert.deepEqual(cover, ["已自定义封面",(await fs.stat(path.join(root,"cover.jpg"))).size]);
    }
    if (occupied) assert.match(await read(result), /^manual\/.*作品描述/);
    else assert.equal(await read(result), "ok", folder);
    assert.deepEqual(await page.evaluate(()=>window.batches), [["01.png","02.png","03.png","04.png"]]);
    await page.close();
  }
  console.log("Dual image handoff verified", upgrade ? "during upgrade" : "stable", mode);
}

async function testImages(native) {
  const url = "https://creator.douyin.com/creator-micro/content/upload?default-tab=3";
  const page = await browser.newPage();
  await page.setRequestInterception(true);
  page.on("request", r => r.url() === url ?
    r.respond({contentType:"text/html; charset=utf-8",body:'<body>上传图文<input type=file accept="image/png" multiple></body>'}) :
    r.abort());
  await page.goto(url);
  const status = await worker.evaluate(async url => {
    const tab = (await chrome.tabs.query({})).find(t => t.url === url);
    const call = async (command, data) => (await chrome.scripting.executeScript({
      target:{tabId:tab.id}, func:transfer, args:["douyin",command,data]
    }))[0].result;
    const presence = (await chrome.scripting.executeScript({
      target:{tabId:tab.id}, func:() => typeof Uint8Array.fromBase64 === "function"
    }))[0].result;
    const results = [presence, await call("start",null)];
    for (const n of [524288, 65537, 17]) {
      const data = Uint8Array.from({length:n}, (_,i) => (i*157 + n) & 255);
      results.push(await call("chunk",{name:"第 1 张.png", type:"image/png", bytes:encodeBytes(data), last:n===17}));
    }
    results.push(await call("send",1));
    return results;
  }, url);
  assert.deepEqual(status,[native,"ok","ok","ok","ok","ok"]);
  const intact = await page.evaluate(async () => {
    const file = document.querySelector("input").files[0];
    const bytes = new Uint8Array(await file.arrayBuffer());
    let at = 0;
    for (const n of [524288, 65537, 17])
      for (let i=0;i<n;i++) if (bytes[at++] !== ((i*157+n)&255)) return false;
    return file.name==="第 1 张.png" && at===bytes.length;
  });
  assert.ok(intact);
  await page.close();
  console.log("Image chunks verified",variant);
}

async function test(site, megabytes, mode) {
  const job = uuid(), token = uuid(), root = path.join(scratch, "CreatorExports/Film-v1", job);
  const folder = path.join(root, token);
  await fs.mkdir(folder, {recursive:true, mode:0o700});
  const size = megabytes * 1e6;
  const movie = await fs.open(path.join(root,"master.mp4"), "w");
  await movie.write("head");
  await movie.write("tail", size - 4);
  await movie.close();
  await fs.writeFile(path.join(root, "lease"), JSON.stringify({id:job,created:instant(),expires:instant()+86400}));
  await fs.writeFile(path.join(folder,"ready"), JSON.stringify({
    platform:site,token,expires:instant()+90,width:1080,height:1920,seconds:7,expected:size
  }));
  const dy = site === "douyin";
  const dest = (dy ? "https://creator.douyin.com/creator-micro/content/upload?default-tab=1" :
     "https://cp.kuaishou.com/article/publish/video?tabType=1") + "#mange-film-" + job + "/" + token;
  const page = await browser.newPage();
  await page.setRequestInterception(true);
  page.on("request", request => {
    if (request.isNavigationRequest() && request.url().split("#")[0] === dest.split("#")[0]) {
      request.respond({contentType:"text/html; charset=utf-8", body:pageHTML(site,mode)});
    } else if (request.url().endsWith("/favicon.ico")) request.respond({status:204});
    else request.abort();
  });
  page.on("pageerror", e => console.error("test page", e.message));
  page.on("console", msg => { if (msg.type() === "error") console.log("console",msg.text().slice(0, 90)); });
  await page.goto(dest);
  const baseline = diskKiB();
  let peakDisk = baseline, nativeMiB = 0;
  let state = "", last = "", response = "", opened = false, cancelled = false;
  const started = tick();
  let begin;
  const memory = new Map();
  while (tick() - started < 200000) {
    response = await read(path.join(folder,"result"));
    if (response) break;
    state = await read(path.join(folder,"state"));
    if (state !== last && process.env.FILM_VERBOSE) console.log(site, state, ((tick()-started)/1000).toFixed(2));
    last = state;
    if (state === "已连接" && !opened) {
      opened = true;
      begin = tick();
      await fs.writeFile(path.join(folder, "deliver"), "");
    }
    if (mode === "cancel" && state.startsWith("传输中") && !cancelled) {
      cancelled = true;
      await fs.writeFile(path.join(folder,"cancel"), "");
    }
    if (mode === "switch" && opened && !cancelled) {
      cancelled = true;
      await page.evaluate(()=>document.querySelector(".user-name").textContent="另一个测试账号");
    }
    if (mode === "reload" && opened && !cancelled) {
      cancelled = true;
      await page.reload();
    }
    if (!opened && tick() - started > 8000) {
      console.log("scratch", scratch, "claimed", !!await read(path.join(folder, "claimed")), "targets",
        browser.targets().map(t=>t.type() + ":" + t.url().split("#")[0]));
      throw Error("test host did not connect");
    }
    const {processInfo} = await inspect.send("SystemInfo.getProcessInfo");
    const ids = processInfo.filter(p=>p.type==="renderer").map(p=>p.id);
    if (ids.length) {
      const stat = execFileSync("/bin/ps", ["-p",ids.join(","),"-o","pid=,rss="],{encoding:"utf8"});
      for (const row of stat.trim().split("\n")) {
        const [pid,rss] = row.trim().split(/\s+/).map(Number);
        if (!rendererFloor.has(pid)) rendererFloor.set(pid,rss);
        const sample = memory.get(pid) ?? {pid,base:rendererFloor.get(pid),peak:rss};
        sample.peak = Math.max(sample.peak, rss);
        memory.set(pid, sample);
      }
    }
    const childStats = execFileSync("/bin/ps",["-axo","rss=,comm="],{encoding:"utf8"});
    for (const line of childStats.split("\n")) {
      if (line.trim().endsWith(host.path)) nativeMiB = Math.max(nativeMiB,parseInt(line)/1024);
    }
    peakDisk = Math.max(peakDisk, diskKiB());
    await wait(150);
  }
  const result = await page.evaluate(()=>[window.result, received]);
  await wait(300);
  const occupancy = await worker.evaluate(async () => {
    const dir = await filmDirectory();
    const entries = [];
    for await (const entry of dir.keys()) entries.push(entry);
    return entries;
  });
  const stats = [...memory.values()].map(v=>({pid:v.pid,extraMiB:+((v.peak-v.base)/1024).toFixed(2)}));
  console.log(JSON.stringify({site,mode,megabytes,seconds:+((tick() - (begin ?? started))/1000).toFixed(2),
    nativeRSSMiB:+nativeMiB.toFixed(2),browserDiskMiB:+((peakDisk-baseline)/1024).toFixed(1),
    response,stats,occupancy,file:result}));
  assert.equal(occupancy.length,0);
  assert.ok(response.length > 0);
  if (mode !== "send" && mode !== "fail") { assert.notEqual(response,"ok"); assert.equal(result[1],0); }
  else {
    assert.equal(result[1],1);
    assert.deepEqual(result[0],["Manga-"+token.slice(0,8)+".mp4",size,"video/mp4","head","tail"]);
    if (mode === "fail") assert.notEqual(response,"ok");
    else assert.equal(response,"ok");
  }
  await page.close();
  await fs.rm(root,{recursive:true,force:true});
}

try {
  console.log("Chrome for Testing",await browser.version(),"local fixtures, isolated profile",variant);
  const target = await browser.waitForTarget(t=>t.type()==="service_worker" && t.url().startsWith("chrome-extension://"+extensionID),
                                             {timeout:10000});
  if (process.env.FILM_VERBOSE) console.log("Worker target",target.url());
  if (variant === "legacy") {
    // Older workers may have created their execution context before the
    // driver's worker wrapper subscribes. Evaluate the same fixture directly.
    const connection = await target.createCDPSession();
    worker = {async evaluate(fn,...args) {
      const response = await connection.send("Runtime.evaluate", {
        expression:"("+fn.toString()+")(..."+JSON.stringify(args)+")", awaitPromise:true, returnByValue:true
      }, {timeout:15000});
      if (response.exceptionDetails) throw Error(response.exceptionDetails.exception?.description ?? response.exceptionDetails.text);
      return response.result.value;
    }};
  } else {
    worker = await target.worker();
    worker.on("console", msg => console.log("worker:",msg.text().slice(0,200)));
  }
  const native = await worker.evaluate(() => {
    const original = globalThis.receiveJSONFilm;
    globalThis.jsonTests = 0;
    globalThis.receiveJSONFilm = (...args) => { ++globalThis.jsonTests; return original(...args); };
    return typeof Uint8Array.fromBase64 === "function" && typeof Uint8Array.prototype.toBase64 === "function";
  });
  if (variant !== "legacy") assert.equal(native,variant==="native");
  console.log("Native Base64 present",native);
  await testImages(native);
  for (const mb of allSizes) {
    await test("douyin",mb,"send");
    await test("kuaishou",mb,"send");
  }
  assert.equal(await worker.evaluate(() => globalThis.jsonTests),["json","legacy"].includes(variant) ? allSizes.length*2 : 0);
  await test("kuaishou",allSizes[0],"fail");
  for (const mode of ["cancel","switch","occupied","login","limit","reload"]) await test("douyin",allSizes[0],mode);
  if (variant === "native") {
    // Only this temporary Chrome for Testing profile. The first command-line
    // load works without developer mode, but reloading an unpacked build needs it.
    const settings = await browser.newPage();
    await settings.goto("chrome://extensions/");
    const toggle = await settings.waitForSelector("extensions-manager >>> extensions-toolbar >>> #devMode");
    if (!await toggle.evaluate(el => el.checked)) await toggle.click();
    await settings.waitForFunction(el => el.checked, {timeout:3000}, toggle);
    await settings.close();
    await testImageHandoff(false, "occupied");
    await testImageHandoff(true);
    const updated = await browser.waitForTarget(t => t !== target && t.type() === "service_worker" && t.url() === target.url(),
      {timeout:12000});
    const next = await updated.worker();
    assert.equal(await next.evaluate(() => chrome.runtime.getManifest().version), "90.0.0");
    await testImageHandoff(false, "shared");
    await testImageHandoff(false, "cover");
  }
} finally {
  await browser.close();
  if (!process.env.FILM_KEEP_PROFILE) await fs.rm(scratch, {recursive:true,force:true});
}
