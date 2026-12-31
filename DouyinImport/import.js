"use strict";
const $ = id => document.getElementById(id);
const show = message => { $("status").textContent = message; };

const selected = () => [...document.querySelectorAll("#targets input:checked")];
const title = site => site === "douyin" ? "抖音" : "快手";
let pages = [];
function validate() {
  $("go").disabled = true;
  if (!selected().length) return show("请至少选择一个平台。");
  if (!pages.length) return show("尚未选择图片");
  for (const {value} of selected()) {
    const {maxCount, maxMB} = sites[value];
    if (pages.length > maxCount || pages.some(f => !/^image\/(png|jpeg|webp)$/.test(f.type) ||
        !f.size || f.size > maxMB * 1_000_000)) {
      return show(title(value) + "支持 1 至 " + maxCount + " 张 PNG、JPEG 或 WebP，每张不超过 " + maxMB + " MB。");
    }
  }
  show("已选 " + pages.length + " 张，请确认顺序。");
  $("go").disabled = false;
}
function select(files) {
  $("go").disabled = true;
  for (const image of $("list").querySelectorAll("img")) URL.revokeObjectURL(image.src);
  $("list").replaceChildren();
  pages = Array.from(files).sort((a,b) => a.name.localeCompare(b.name, "zh-CN", {numeric:true}));
  validate();
  if ($("go").disabled) return;
  for (const file of pages) {
    const tile = document.createElement("figure"), image = new Image(), label = document.createElement("figcaption");
    image.src = URL.createObjectURL(file);
    label.textContent = file.name;
    tile.append(image, label);
    $("list").append(tile);
  }
}
$("pick").onclick = () => $("files").click();
$("files").onchange = e => select(e.target.files);
$("sample").onclick = async () => {
  try {
    select(await Promise.all(["01.png","02.png","03.png"].map(async name => {
      const r = await fetch("sample/" + name);
      if (!r.ok) throw Error();
      return new File([await r.blob()], name, {type:"image/png"});
    })));
  } catch { show("读取测试图片失败。"); }
};

$("targets").onchange = () => select(pages);
async function* chunks(files) {
  const chunk = 512 * 1024;
  for (const file of files) {
    for (let pos = 0; pos < file.size; pos += chunk) {
      const bytes = encodeBytes(new Uint8Array(await file.slice(pos, pos + chunk).arrayBuffer()));
      yield {bytes, name:file.name, type:file.type, last:pos + chunk >= file.size};
    }
  }
}
$("go").onclick = async () => {
  const targets = selected();
  const batch = pages.slice();
  const statuses = new Map(targets.map(el => [el.value, "正在准备…"]));
  function update(site, message) {
    statuses.set(site, message);
    show([...statuses].map(([id, msg]) => title(id) + "　" + msg).join("\n"));
  }
  for (const el of document.querySelectorAll("button,fieldset")) el.disabled = true;
  const results = await Promise.all(targets.map(async target => {
    const site = target.value;
    try {
      update(site, "正在后台打开图文上传页…");
      const tab = await chrome.tabs.create({active:false, url:sites[site].url});
      await upload(site, tab.id, batch.length, chunks(batch), message => update(site, message));
      return true;
    } catch (error) {
      update(site, error.message);
      return false;
    }
  }));
  if (results.includes(false)) {
    targets.forEach((el, i) => { el.checked = !results[i]; });
    $("go").disabled = false;
  }
  $("targets").disabled = $("pick").disabled = $("sample").disabled = false;
  $("files").value = "";
};
