"use strict";

// This entire function is serialized into the isolated world of the exact
// document which acknowledged this batch. It never submits a form.
async function fillPost(site, count, post, verifyOnly = false) {
  const dy = site === "douyin";
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
  const visible = el => el.getClientRects().length && getComputedStyle(el).visibility !== "hidden";
  const all = (selector, root = document) => [...root.querySelectorAll(selector)].filter(visible);
  const only = list => list.length === 1 ? list[0] : null;
  const clean = s => s.replace(/\r\n?/g, "\n").replace(/[\u200B\uFEFF]/g, "").replace(/\u00a0/g, " ").trim();
  const value = el => clean(el.isContentEditable ? el.innerText : el.value);
  const hint = el => ["placeholder","aria-label","data-placeholder"].map(attr => el.getAttribute(attr) || "").join(" ");
  function sameBatch() {
    const here = dy ? location.origin === "https://creator.douyin.com" && location.pathname === "/creator-micro/content/post/image" :
      location.origin === "https://cp.kuaishou.com" && location.pathname.startsWith("/article/publish/");
    if (!here || !document.body) return false;
    const text = document.body.innerText;
    const n = dy ? text.match(/已添加\s*(\d+)\s*张图片/) :
      text.match(/(\d+)\s*\/\s*31(?!\d)/) || text.match(/已(?:添加|上传)\s*(\d+)\s*张/);
    return Number(n?.[1]) === count;
  }
  if (!sameBatch()) return "页面已变化，请手动填写发布信息。";

  function titleField() {
    return only(all('input:not(:disabled):not([readonly])').filter(el => /作品标题|图文标题/.test(hint(el))));
  }
  function descriptionField() {
    const inputs = all('textarea:not(:disabled):not([readonly]),[contenteditable="true"],[contenteditable="plaintext-only"]')
      .filter(el => !el.parentElement.isContentEditable && !/标题|评论|搜索|私信|回复/.test(hint(el)));
    const matches = inputs.filter(el => /作品描述|话题和描述|添加描述|图文描述/.test(hint(el)));
    if (matches.length) return only(matches);
    if (dy) {
      const zones = inputs.filter(el => el.matches(".zone-container"));
      if (zones.length) return only(zones);
    }
    // Rich editors often render their placeholder as a sibling.
    for (const el of inputs) {
      for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
        if (!/作品描述|话题和描述/.test(p.innerText)) continue;
        if (!/发布设置|发布时间/.test(p.innerText) && inputs.filter(input => p.contains(input)).length === 1) return el;
        break;
      }
    }
    return null;
  }
  function setInput(el, text) {
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, "value").set.call(el, text);
    el.dispatchEvent(new InputEvent("input", {bubbles:true, inputType:"insertText", data:text}));
    el.dispatchEvent(new Event("change", {bubbles:true}));
  }
  async function write(el, text) {
    if (!el || value(el) || el === document.activeElement || !sameBatch()) return;
    el.focus({preventScroll:true});
    if (value(el)) return;
    if (el.isContentEditable) {
      const range = document.createRange();
      range.selectNodeContents(el);
      range.collapse(true);
      const selection = getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      // Let a rich editor update its own model through its plain text paste handler.
      const data = new DataTransfer();
      data.setData("text/plain", text);
      const paste = new ClipboardEvent("paste", {bubbles:true, cancelable:true, clipboardData:data});
      if (el.dispatchEvent(paste) && !value(el) && el.contains(getSelection().anchorNode)) {
        document.execCommand("insertText", false, text);
      }
    } else {
      setInput(el, text);
    }
    await wait(80);
    el.blur();
  }

  // Douyin pairs a custom checkbox with a sibling caption. Kuaishou
  // wraps a radio in a label. Click only the unique option for this caption.
  function scheduleChoice() {
    const controls = new Set();
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    const selector = 'input[type=radio],input[type=checkbox],[role=radio],[role=checkbox]';
    while (walker.nextNode()) {
      const node = walker.currentNode;
      if (node.nodeValue.trim() !== "定时发布") continue;
      let p = node.parentElement;
      if (!visible(p) || p.closest("button,a,[contenteditable=true]")) continue;
      for (; p && p !== document.body; p = p.parentElement) {
        if (p.innerText.includes("立即发布")) break;
        const control = p.matches(selector) ? p : p.control || only([...p.querySelectorAll(selector)]);
        if (control?.matches(selector)) {
          controls.add(control);
          break;
        }
      }
    }
    return only([...controls]);
  }
  const checked = el => !!el && (el.checked || el.getAttribute("aria-checked") === "true");
  function timeFields(choice) {
    for (let p = choice?.parentElement; p && p !== document.body; p = p.parentElement) {
      const fields = all('input:not(:disabled)', p).filter(el =>
        ["datetime-local","date","time"].includes(el.type) ||
        (el.type === "text" && (/时间|日期|年.月|yyyy/i.test(hint(el)) ||
          /^\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}|^\d{1,2}:\d\d/.test(el.value) ||
          el.closest('[class*="picker" i],[class*="date" i]'))));
      if (fields.length) return fields;
      if (/作品描述/.test(p.innerText)) break;
    }
    return [];
  }
  const pad = n => String(n).padStart(2, "0");
  const date = new Date(post.scheduledAt * 1000);
  const day = [date.getFullYear(),pad(date.getMonth()+1),pad(date.getDate())].join("-");
  const time = pad(date.getHours()) + ":" + pad(date.getMinutes());
  function plannedValues(fields) {
    if (fields.length === 1) {
      const el = fields[0];
      if (el.type === "date" || el.type === "time") return [];
      const sep = el.type === "datetime-local" ? "T" : " ";
      const seconds = /:\d\d:\d\d$/.test(el.value) || (!dy && !el.value && el.placeholder === "选择日期时间");
      const suffix = seconds ? ":00" : "";
      return [day + sep + time + suffix];
    }
    if (fields.length === 2) {
      const values = fields.map(el => el.type === "time" || /^\d{1,2}:\d\d/.test(el.value) ||
        /选择时间|时分/.test(hint(el)) ? time : day);
      if (values.includes(day) && values.includes(time)) return values;
    }
    return [];
  }
  // Kuaishou uses a read-only Ant picker. Its text is a preview until
  // the day, hour and minute have been committed inside this popup.
  async function pickKuaishou(field) {
    const panel = () => only(all('[class*="picker-dropdown"]:not([class*="hidden"])')
      .filter(el => /(^|\s)[\w-]*picker-dropdown(\s|$)/.test(el.className) && el.querySelector("td[title]")));
    const allowed = el => el && !el.matches(":disabled,[aria-disabled=true],[class*=disabled]");
    const current = () => sameBatch() && checked(scheduleChoice()) && field.isConnected && panel();
    if (!panel()) field.click();
    for (let i = 0; !panel() && i < 12; i++) await wait(100);
    for (let n = 0; n < 13; n++) {
      const root = current();
      if (!root) return false;
      const cell = only(all('td[title="' + day + '"]', root));
      if (allowed(cell) && !/outside/.test(cell.className)) {
        (cell.firstElementChild || cell).click();
        break;
      }
      const first = all('td[title$="-01"]', root).find(el => /in-view/.test(el.className));
      const next = only(all('button[class*="header-next-btn"]', root));
      if (!first || first.title.slice(0,7) >= day.slice(0,7) || !allowed(next) || n === 12) return false;
      next.click();
      await wait(150);
    }
    for (const [index, part] of time.split(":").entries()) {
      await wait(130);
      const root = current();
      if (!root) return false;
      const cols = all('ul[class*="time-panel-column"]', root);
      if (cols.length !== 2) return false;
      const cell = only(all("li", cols[index]).filter(el => el.innerText.trim() === part));
      if (!allowed(cell)) return false;
      (cell.firstElementChild || cell).click();
    }
    await wait(180);
    const root = current();
    if (!root) return false;
    const ok = only(all('button', root).filter(el => el.innerText.replace(/\s/g, "") === "确定"));
    if (!allowed(ok) || ok.form && ok.type === "submit") return false;
    ok.click();
    field.blur();
    // A background tab can freeze the dropdown's exit transition.
    // Check the committed field after blur, not the animation's last frame.
    await wait(350);
    return sameBatch() && (document.hidden || !panel());
  }
  async function schedule() {
    let choice = scheduleChoice();
    for (let i = 0; !choice && i < 10; i++) {
      await wait(160);
      choice = scheduleChoice();
    }
    if (!choice || date.getTime() <= Date.now() || !sameBatch()) return false;
    if (!checked(choice)) {
      if (choice.getAttribute("aria-disabled") === "true" || choice.matches(":disabled")) return false;
      choice.click();
    } else {
      // Do not replace a schedule the user already chose.
      return true;
    }
    for (let i = 0; i < 12; i++) {
      await wait(150);
      const current = scheduleChoice();
      if (!checked(current)) continue;
      const fields = timeFields(current);
      const values = plannedValues(fields);
      if (!values.length) continue;
      if (!dy && fields.length === 1 && fields[0].readOnly &&
          !fields[0].matches(".ant-calendar-picker-input")) return pickKuaishou(fields[0]);
      for (const [i, el] of fields.entries()) {
        if (!sameBatch() || !el.isConnected) return false;
        if (el.matches(':disabled')) return false;
        el.focus({preventScroll:true});
        el.click();
        await wait(100);
        // Older Ant calendars open a separate text input over a readonly display.
        const popup = only(all(".ant-calendar-picker-container .ant-calendar-input, .ant-picker-dropdown input.ant-picker-input"));
        const input = popup || el;
        if (input.readOnly || !input.isConnected || !sameBatch()) return false;
        input.focus({preventScroll:true});
        setInput(input, values[i]);
        await wait(120);
        // A synthetic key event has no implicit form submission. Scope it to
        // the date widget's own handler, never the page or publish button.
        if (input.type === "text" && input.matches(".semi-input,.ant-calendar-input,.ant-calendar-picker-input,.ant-picker-input input")) {
          input.dispatchEvent(new KeyboardEvent("keydown",
            {key:"Enter", code:"Enter", keyCode:13, which:13, bubbles:true, cancelable:true}));
        }
        await wait(100);
        input.blur();
      }
      return true;
    }
    return false;
  }
  function verifiedSchedule() {
    const choice = scheduleChoice();
    if (!checked(choice) || date.getTime() <= Date.now()) return false;
    const fields = timeFields(choice), values = plannedValues(fields);
    return values.length > 0 && fields.every((el, i) => el.value === values[i] && el.checkValidity() &&
      !el.closest('[aria-invalid=true],.is-error,.ant-form-item-has-error'));
  }

  const checks = [];
  const requested = [[dy && post.title, titleField, "抖音标题"], [post.text, descriptionField, "作品描述"]];
  for (let i = 0; i < 10 && requested.some(([text, find]) => text && !find()); i++) await wait(150);
  for (const [text, find, label] of requested) {
    if (!text) continue;
    if (!verifyOnly) {
      try { await write(find(), text); } catch { /* verify below */ }
    }
    checks.push([label, () => {
      const el = find();
      return el && value(el) === clean(text) && !el.closest('[aria-invalid=true]');
    }]);
  }
  if (post.scheduledAt != null) {
    const set = verifyOnly || await schedule().catch(() => false);
    if (set && !dy) {
      for (let i = 0; i < 12 && !verifiedSchedule(); i++) await wait(180);
    }
    checks.push(["定时发布", () => set && verifiedSchedule()]);
  }
  await wait(350);
  if (!sameBatch()) return "请在网页核对发布信息。";
  const missing = checks.filter(([, verify]) => !verify()).map(([label]) => label);
  return missing.length ? "请在网页核对并补填" + missing.join("、") + "。" : "";
}
