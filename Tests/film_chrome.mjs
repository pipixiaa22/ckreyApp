// Run only against a fresh Chrome for Testing profile, with all page
// navigation intercepted locally. This test never signs in or publishes.
import fs from "node:fs/promises";
import path from "node:path";
import {execFileSync} from "node:child_process";
import {createHash, randomUUID} from "node:crypto";
import assert from "node:assert/strict";
import {pathToFileURL} from "node:url";

const tools = path.resolve(process.env.FILM_BROWSER_DIR || ".build/film-dev/browser");
const {default: puppeteer} = await import(pathToFileURL(path.join(tools, "node_modules/puppeteer-core/lib/puppeteer/puppeteer-core.js")));
const scratch = await fs.mkdtemp(path.resolve(".build/chrome-video-"));
const userDataDir = path.join(scratch, "Profile");
const executablePath = path.join(tools, "chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing");
const app = path.resolve(".build/Build/Products/Debug/漫格.app/Contents");
const extension = path.join(app, "Resources/DouyinImport");
const extensionID = createHash("sha256").update(extension).digest("hex").slice(0, 32)
  .replace(/[0-9a-f]/g, n => "abcdefghijklmnop"[parseInt(n, 16)]);
const hosts = path.join(userDataDir, "NativeMessagingHosts");
await fs.mkdir(hosts, {recursive:true});
const host = {name:"local.mangastudio.film", description:"isolated video check",
  path:path.join(app,"MacOS/漫格"), type:"stdio",allowed_origins:["chrome-extension://" + extensionID + "/"]};
await fs.writeFile(path.join(hosts, host.name + ".json"), JSON.stringify(host));
const browser = await puppeteer.launch({
  executablePath, userDataDir, headless:true, enableExtensions:[extension], pipe:true,
  env:{...process.env, MANGA_STUDIO_TEST_ROOT:scratch},
  args:["--disable-background-networking", "--no-first-run", "--no-default-browser-check",
        "--host-resolver-rules=MAP * ~NOTFOUND", "--disable-component-update", "--disable-sync"]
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
const diskKiB = () => Number(execFileSync("/usr/bin/du", ["-sk",userDataDir], {encoding:"utf8"}).split(/\s/)[0]);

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
  console.log("Chrome for Testing",await browser.version(),"local fixtures, isolated profile");
  const target = await browser.waitForTarget(t=>t.type()==="service_worker" && t.url().startsWith("chrome-extension://"+extensionID),
                                             {timeout:10000});
  worker = await target.worker();
  worker.on("console", msg => console.log("worker:",msg.text().slice(0,200)));
  for (const mb of allSizes) {
    await test("douyin",mb,"send");
    await test("kuaishou",mb,"send");
  }
  await test("kuaishou",allSizes[0],"fail");
  for (const mode of ["cancel","switch","occupied","login","limit","reload"]) await test("douyin",allSizes[0],mode);
} finally {
  await browser.close();
  if (!process.env.FILM_KEEP_PROFILE) await fs.rm(scratch, {recursive:true,force:true});
}
