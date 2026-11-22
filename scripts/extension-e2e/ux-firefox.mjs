// Interactive-path check in a visible Firefox window with the extension exactly as shipped (no
// test host permissions): the toolbar popup opened the way a click opens it (granting activeTab),
// keyboard-only use of the popup, context menus, light/dark rendering and error states.
//
//   node scripts/extension-e2e/ux-firefox.mjs [screenshot-folder]
//
// Quit Nokren first to include its automatic launch. Results go to the configured folders.
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { Marionette } from "./marionette.mjs";

const repo = path.resolve(import.meta.dirname, "../..");
const shots = path.resolve(process.argv[2] ?? fs.mkdtempSync(path.join(os.tmpdir(), "nokren-ux-shots-")));
fs.mkdirSync(shots, { recursive: true });
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "nokren-ux-"));
const uuid = "6f1b2c3d-1111-4222-8333-944455556666";
const results = [];
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const clipboard = () => execFileSync("pbpaste").toString();
async function check(name, body) {
  try {
    const detail = await body();
    results.push(true);
    console.log(`PASS ${name}${detail ? ` — ${detail}` : ""}`);
  } catch (error) {
    results.push(false);
    console.log(`FAIL ${name} — ${error.message}`);
  }
}
function assert(condition, message) { if (!condition) throw new Error(message); }
async function until(predicate, seconds, what) {
  for (let i = 0; i < seconds * 4; i++) {
    const value = await predicate();
    if (value) return value;
    await sleep(250);
  }
  throw new Error(`timed out waiting for ${what}`);
}

const profile = path.join(scratch, "profile");
fs.mkdirSync(profile);
fs.writeFileSync(path.join(profile, "user.js"), [
  `user_pref("extensions.webextensions.uuids", ${JSON.stringify(JSON.stringify({ "browser@nokren.app": uuid }))});`,
  `user_pref("browser.shell.checkDefaultBrowser", false);`,
  `user_pref("datareporting.policy.dataSubmissionEnabled", false);`,
  `user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);`,
  `user_pref("browser.startup.homepage_override.mstone", "ignore");`,
  `user_pref("app.update.disabledForTesting", true);`,
  `user_pref("marionette.port", 2830);`,
  // Keeps the toolbar button visible instead of inside the extensions panel.
  `user_pref("extensions.unifiedExtensions.enabled", true);`,
].join("\n"));
const firefox = spawn("/Applications/Firefox.app/Contents/MacOS/firefox", ["-marionette", "-no-remote", "-profile", profile],
  { env: { ...process.env, MOZ_REMOTE_ALLOW_SYSTEM_ACCESS: "1" }, stdio: "ignore" });
const m = await Marionette.connect(2830);
await m.send("WebDriver:NewSession", { capabilities: {} });
await m.send("Addon:Install", { path: path.join(repo, "Extension"), temporary: true });

async function chrome(body, args = []) {
  await m.send("Marionette:SetContext", { value: "chrome" });
  try {
    const value = await m.script(`const done = arguments[arguments.length - 1]; (async () => { ${body} })().then(done, (e) => done({ error: String(e) }));`, args);
    if (value?.error) throw new Error(value.error);
    return value;
  } finally {
    await m.send("Marionette:SetContext", { value: "content" });
  }
}

// The real toolbar popup, opened through the action's own trigger (what a click or the keyboard
// shortcut runs; it grants activeTab).
async function openToolbarPopup() {
  await chrome(`
    const { ExtensionParent } = ChromeUtils.importESModule("resource://gre/modules/ExtensionParent.sys.mjs");
    const win = Services.wm.getMostRecentWindow("navigator:browser");
    win.focus();
    const extension = WebExtensionPolicy.getByID("browser@nokren.app").extension;
    const action = ExtensionParent.apiManager.global.browserActionFor(extension);
    action.triggerAction(win);
    return true;`);
  // The popup focuses its first enabled action once it has talked to Nokren.
  await sleep(2500);
}

// Runs `script` inside the open popup (an out-of-process browser Marionette can't switch into)
// as a frame script, and returns what it sends back. nsITextInputProcessor makes trusted key
// events, so Enter on a focused button activates it as a keystroke would.
async function inPopup(script) {
  return chrome(`
    const win = Services.wm.getMostRecentWindow("navigator:browser");
    const ext = WebExtensionPolicy.getByID("browser@nokren.app").extension;
    const granted = ext.tabManager.hasActiveTabPermission(win.gBrowser.selectedTab);
    const browser = win.document.querySelector(".webextension-popup-browser");
    if (!browser) return { granted, open: false };
    return await new Promise((resolve) => {
      const mm = browser.messageManager;
      const listener = (message) => { mm.removeMessageListener("nokren-ux", listener); resolve({ granted, open: true, ...message.data }); };
      mm.addMessageListener("nokren-ux", listener);
      mm.loadFrameScript("data:," + encodeURIComponent(arguments[0]), false);
      setTimeout(() => resolve({ granted, open: true, timeout: true }), 3000);
    });`, [`(() => {
      const document = content.document;
      const keys = (names) => {
        const processor = Cc["@mozilla.org/text-input-processor;1"].createInstance(Ci.nsITextInputProcessor);
        processor.beginInputTransactionForTests(content);
        for (const name of names) {
          const event = new content.KeyboardEvent("", { key: name, code: name, keyCode: { Enter: 13, ArrowDown: 40, ArrowUp: 38, Escape: 27 }[name] });
          processor.keydown(event);
          processor.keyup(event);
        }
      };
      ${script}
      sendAsyncMessage("nokren-ux", { status: document.getElementById("status")?.textContent, host: document.getElementById("page-host")?.textContent,
        focus: document.activeElement?.id,
        visible: [...document.querySelectorAll(".actions button")].filter((b) => b.getBoundingClientRect().height > 0).map((b) => b.id),
        scheme: content.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light" });
    })()`]);
}

async function popupState() { return inPopup(""); }
async function press(...names) { return inPopup(`keys(${JSON.stringify(names)});`); }
async function closePopup() {
  await chrome(`Services.wm.getMostRecentWindow("navigator:browser").document.querySelector(".webextension-popup-browser")?.closest("panel")?.hidePopup(); return true;`);
}

async function navigate(url) {
  await m.send("WebDriver:Navigate", { url });
  await sleep(1500);
}

async function contextMenu(selector, item) {
  for (let attempt = 0; attempt < 3; attempt++) {
    const result = await contextMenuOnce(selector, item);
    if (!result.notOpen) return result;
    await sleep(500);
  }
  return { notOpen: true };
}

async function contextMenuOnce(selector, item) {
  const element = await m.send("WebDriver:FindElement", { using: "css selector", value: selector });
  const id = Object.values(element.value ?? element)[0];
  await m.send("WebDriver:PerformActions", { actions: [{ type: "pointer", id: "mouse", parameters: { pointerType: "mouse" }, actions: [
    { type: "pointerMove", origin: { "element-6066-11e4-a52e-4f735466cecf": id }, x: 0, y: 0 },
    { type: "pointerDown", button: 2 }, { type: "pointerUp", button: 2 }] }] });
  await m.send("WebDriver:ReleaseActions");
  await sleep(800);
  return chrome(`
    const win = Services.wm.getMostRecentWindow("navigator:browser");
    const menu = win.document.getElementById("contentAreaContextMenu");
    for (let i = 0; i < 30 && menu.state !== "open"; i++) await new Promise((r) => setTimeout(r, 100));
    if (menu.state !== "open") return { notOpen: true };
    const entry = [...menu.querySelectorAll("menuitem")].find((node) => node.id.startsWith("browser_nokren_app-menuitem-_" + arguments[0]));
    if (!entry || entry.hidden) { menu.hidePopup(); return { missing: [...menu.querySelectorAll("menuitem")].filter((n) => n.id.includes("nokren")).map((n) => n.id) }; }
    // Firefox folds an extension's items into a "Nokren" submenu when more than one applies (a link
    // gets Copy Clean Link and Download).
    const popup = entry.closest("menupopup");
    if (popup !== menu) {
      popup.parentElement.openMenu(true);
      for (let i = 0; i < 30 && popup.state !== "open"; i++) await new Promise((r) => setTimeout(r, 100));
    }
    popup.activateItem(entry);
    return { clicked: (popup !== menu ? popup.parentElement.label + " › " : "") + entry.label };`, [item]);
}

async function screenshotPopupPage(name, scheme, query) {
  await chrome(`Services.prefs.setIntPref("layout.css.prefers-color-scheme.content-override", arguments[0] === "dark" ? 0 : 1); return true;`, [scheme]);
  const before = await m.send("WebDriver:GetWindowHandles");
  await chrome(`
    const win = Services.wm.getMostRecentWindow("navigator:browser");
    const tab = win.gBrowser.addTab(arguments[0], { triggeringPrincipal: Services.scriptSecurityManager.getSystemPrincipal() });
    win.gBrowser.selectedTab = tab;
    return true;`, [`moz-extension://${uuid}/popup.html${query}`]);
  const after = await m.send("WebDriver:GetWindowHandles");
  const handle = after.find((candidate) => !before.includes(candidate)) ?? after.at(-1);
  await m.send("WebDriver:SwitchToWindow", { handle });
  await m.send("WebDriver:SetWindowRect", { width: 900, height: 700 }).catch(() => {});
  await sleep(2500);
  const reply = await m.send("WebDriver:ExecuteScript", { script: `return { status: document.getElementById("status").textContent, host: document.getElementById("page-host").textContent, disabled: [...document.querySelectorAll(".actions button:not([hidden])")].filter((b) => b.disabled).length, background: getComputedStyle(document.body).backgroundColor }`, args: [] });
  const state = reply.value ?? reply;
  const shot = await m.send("WebDriver:TakeScreenshot", { full: false });
  const png = shot.value ?? shot;
  fs.writeFileSync(path.join(shots, `${name}.png`), Buffer.from(png, "base64"));
  await m.send("WebDriver:CloseWindow");
  await m.send("WebDriver:SwitchToWindow", { handle: before[0] });
  return state;
}

try {
  await check("toolbar popup + activeTab + keyboard (Enter) copies the clean link; Nokren starts by itself", async () => {
    execFileSync("pbcopy", { input: "before" });
    await navigate("https://example.com/?utm_source=ux&utm_medium=check&id=3");
    await openToolbarPopup();
    const state = await until(async () => { const s = await popupState(); return s.focus === "action-clean" && s; }, 20, "the popup to be ready");
    assert(state.granted && state.host === "example.com", `activeTab not granted: ${JSON.stringify(state)}`);
    assert(JSON.stringify(state.visible) === JSON.stringify(["action-clean", "action-video", "action-audio", "action-article"]), `visible actions: ${state.visible}`);
    await press("Enter");
    const copied = await until(() => clipboard() !== "before" && clipboard(), 15, "the clipboard");
    assert(copied === "https://example.com/?id=3", copied);
    const running = execFileSync("pgrep", ["-f", "Nokren.app/Contents/MacOS/Nokren"]).toString().trim();
    return `${copied}; Nokren pid ${running.split("\n")[0]}`;
  });

  await check("arrow keys reach Save Page as Markdown; activeTab covers the page capture", async () => {
    await closePopup();
    await navigate("https://www.gnu.org/philosophy/free-sw.en.html");
    const before = new Set(fs.readdirSync(path.join(os.homedir(), "Downloads")));
    await openToolbarPopup();
    await until(async () => (await popupState()).focus === "action-clean", 20, "the popup to be ready");
    const moved = await press("ArrowDown", "ArrowDown", "ArrowDown");
    assert(moved.focus === "action-article", `focus after three ArrowDown: ${moved.focus}`);
    await press("Enter");
    const file = await until(() => fs.readdirSync(path.join(os.homedir(), "Downloads")).find((name) => !before.has(name) && name.endsWith(".md")), 60, "the Markdown file");
    const markdown = fs.readFileSync(path.join(os.homedir(), "Downloads", file), "utf8");
    assert(/free software/i.test(markdown), markdown.slice(0, 100));
    return file;
  });

  await check("context menu on a link: Copy Clean Link", async () => {
    await closePopup();
    execFileSync("pbcopy", { input: "before" });
    await navigate(`data:text/html,<p style="font:40px sans-serif"><a id="l" href="https://example.com/article?utm_source=ctx&fbclid=abc&id=9">tracked link</a></p>`);
    const menu = await contextMenu("#l", "clean-link");
    assert(menu.clicked, `menu item not found: ${JSON.stringify(menu)}`);
    const copied = await until(() => clipboard() !== "before" && clipboard(), 15, "the clipboard");
    assert(copied === "https://example.com/article?id=9", copied);
    return `${menu.clicked} → ${copied}`;
  });

  await check("context menu on a selection: Copy Clean Links from Selection", async () => {
    execFileSync("pbcopy", { input: "before" });
    await navigate(`data:text/html,<p id="s" style="font:24px sans-serif">see https://a.example/x?utm_campaign=y and https://b.example/?gclid=1&q=2.</p>`);
    await m.send("WebDriver:ExecuteScript", { script: `const r = document.createRange(); r.selectNodeContents(document.getElementById("s")); getSelection().removeAllRanges(); getSelection().addRange(r); return true;`, args: [] });
    const menu = await contextMenu("#s", "clean-selection");
    assert(menu.clicked, `menu item not found: ${JSON.stringify(menu)}`);
    const copied = await until(() => clipboard() !== "before" && clipboard(), 15, "the clipboard");
    assert(copied === "https://a.example/x\nhttps://b.example/?q=2", JSON.stringify(copied));
    return JSON.stringify(copied);
  });

  await check("light and dark rendering, success and disabled states", async () => {
    const light = await screenshotPopupPage("popup-light", "light", "");
    const dark = await screenshotPopupPage("popup-dark", "dark", "");
    // Opened as its own tab, the popup's "current tab" is itself: not a web page, so every action is off.
    assert(light.disabled > 0 && dark.disabled > 0, JSON.stringify({ light, dark }));
    assert(light.background !== dark.background, `same background in both schemes: ${light.background}`);
    // The real popup follows the scheme too.
    await chrome(`Services.prefs.setIntPref("layout.css.prefers-color-scheme.content-override", 0); return true;`);
    await navigate("https://example.com/");
    await openToolbarPopup();
    const popup = await until(async () => { const s = await popupState(); return s.focus && s; }, 20, "the popup");
    await closePopup();
    assert(popup.scheme === "dark", `real popup scheme: ${popup.scheme}`);
    return `light ${light.background}, dark ${dark.background}; real popup dark; screenshots in ${shots}`;
  });
} finally {
  try { await m.send("Marionette:Quit", { flags: ["eForceQuit"] }); } catch {}
  firefox.kill();
  m.close();
  fs.rmSync(scratch, { recursive: true, force: true });
}
console.log(`\n${results.filter(Boolean).length}/${results.length} passed`);
process.exit(results.every(Boolean) ? 0 : 1);
