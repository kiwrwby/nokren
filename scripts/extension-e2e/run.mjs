// End-to-end check of the Nokren extension in a real browser against the real app:
// popup UI → native messaging → nokren-browser-host → app socket → engines → files on disk.
//
//   node scripts/extension-e2e/run.mjs firefox
//   node scripts/extension-e2e/run.mjs chromium /path/to/"Google Chrome for Testing.app"
//
// Needs: Nokren built (build/DerivedData), its host manifests installed (Settings → Browser
// Extension → Set Up, or `nokren-browser-host --install`), network access. Results land in the app's
// configured folders (Downloads by default) and are listed at the end.
//
// NOKREN_E2E_HOME=<folder> runs against a copy of Nokren started with CFFIXED_USER_HOME=<folder>
// (scripts/qa/isolated-app.sh): the browser gets the same home, so it reads the host manifests,
// and the helper finds the socket, inside it; staging and Downloads are read from it, and the
// clean-link check doesn't touch the clipboard.
//
// The one thing not exercised is the toolbar click: headless browsers can't open the popup, so the
// popup page is opened as a tab aimed at the page under test (`popup.html?tab=<id>`) and the test
// profile is given host access in place of the activeTab grant a click would give.
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { Marionette } from "./marionette.mjs";

const repo = path.resolve(import.meta.dirname, "../..");
const extensionSource = path.join(repo, "Extension");
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "nokren-e2e-"));
const isolatedHome = process.env.NOKREN_E2E_HOME;
const home = isolatedHome ?? os.homedir();
const browserEnv = isolatedHome ? { CFFIXED_USER_HOME: isolatedHome } : {};
const staging = path.join(home, "Library/Caches/Nokren/browser");
const browserName = process.argv[2] ?? "firefox";
const results = [];
const outputs = [];

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// After Quit/Close the browser keeps writing its profile until it has exited; removing the profile earlier failed
// with ENOTEMPTY.
async function waitForExit(child, ms = 10000) {
  if (child.exitCode !== null || child.signalCode !== null) return;
  await Promise.race([new Promise((resolve) => child.once("exit", resolve)), sleep(ms)]);
}
function record(name, ok, detail = "") {
  results.push({ name, ok, detail });
  console.log(`${ok ? "PASS" : "FAIL"} ${name}${detail ? ` — ${detail}` : ""}`);
}
async function check(name, body) {
  try {
    const detail = await body();
    record(name, true, detail ?? "");
  } catch (error) {
    record(name, false, error.message);
  }
}
function assert(condition, message) {
  if (!condition) throw new Error(message);
}

// MARK: Firefox (Marionette)

class FirefoxDriver {
  static uuid = "6f1b2c3d-1111-4222-8333-944455556666";
  async start() {
    const profile = path.join(scratch, "firefox-profile");
    fs.mkdirSync(profile);
    fs.writeFileSync(path.join(profile, "user.js"), [
      `user_pref("extensions.webextensions.uuids", ${JSON.stringify(JSON.stringify({ "browser@nokren.app": FirefoxDriver.uuid }))});`,
      `user_pref("browser.shell.checkDefaultBrowser", false);`,
      `user_pref("datareporting.policy.dataSubmissionEnabled", false);`,
      `user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);`,
      `user_pref("browser.startup.homepage_override.mstone", "ignore");`,
      `user_pref("app.update.disabledForTesting", true);`,
      `user_pref("marionette.port", 2829);`,
    ].join("\n"));
    this.process = spawn("/Applications/Firefox.app/Contents/MacOS/firefox", ["-headless", "-marionette", "-no-remote", "-profile", profile],
      { env: { ...process.env, ...browserEnv, MOZ_REMOTE_ALLOW_SYSTEM_ACCESS: "1" }, stdio: "ignore" });
    this.m = await Marionette.connect(2829);
    await this.m.send("WebDriver:NewSession", { capabilities: {} });
    await this.m.send("Addon:Install", { path: extensionSource, temporary: true });
    await this.chrome(`
      const { ExtensionPermissions } = ChromeUtils.importESModule("resource://gre/modules/ExtensionPermissions.sys.mjs");
      const policy = WebExtensionPolicy.getByID("browser@nokren.app");
      await ExtensionPermissions.add("browser@nokren.app", { permissions: [], origins: ["<all_urls>"] }, policy.extension);
      return true;`);
    this.base = `moz-extension://${FirefoxDriver.uuid}`;
  }

  async chrome(body, args = []) {
    await this.m.send("Marionette:SetContext", { value: "chrome" });
    const value = await this.m.script(`const done = arguments[arguments.length - 1]; (async () => { ${body} })().then(done, (e) => done({ error: String(e) }));`, args);
    await this.m.send("Marionette:SetContext", { value: "content" });
    return value;
  }

  // A web tab, then the popup page in another tab aimed at it.
  async openPopupFor(url) {
    const before = await this.m.send("WebDriver:GetWindowHandles");
    await this.chrome(`
      const win = Services.wm.getMostRecentWindow("navigator:browser");
      const principal = Services.scriptSecurityManager.getSystemPrincipal();
      const web = win.gBrowser.addTab(arguments[0], { triggeringPrincipal: principal });
      win.gBrowser.selectedTab = web;
      await new Promise((resolve) => { const started = Date.now(); const tick = () => (!web.linkedBrowser.webProgress?.isLoadingDocument && (arguments[0] === "about:blank" || web.linkedBrowser.currentURI.spec !== "about:blank")) || Date.now() - started > 20000 ? resolve() : setTimeout(tick, 200); setTimeout(tick, 500); });
      const { ExtensionParent } = ChromeUtils.importESModule("resource://gre/modules/ExtensionParent.sys.mjs");
      const id = ExtensionParent.apiManager.global.tabTracker.getId(web);
      const popup = win.gBrowser.addTab(arguments[1] + "/popup.html?tab=" + id, { triggeringPrincipal: principal });
      win.gBrowser.selectedTab = popup;
      return id;`, [url, this.base]);
    const after = await this.m.send("WebDriver:GetWindowHandles");
    const handle = after.find((candidate) => !before.includes(candidate) && candidate) ?? after.at(-1);
    // Two tabs were added; the popup is the last.
    await this.m.send("WebDriver:SwitchToWindow", { handle: after.at(-1) ?? handle });
    await sleep(1500);
  }

  async eval(body) {
    const value = await this.m.script(`const done = arguments[arguments.length - 1]; (async () => { ${body} })().then(done, (e) => done({ error: String(e?.message ?? e) }));`);
    if (value && typeof value === "object" && "error" in value && Object.keys(value).length === 1) throw new Error(value.error);
    return value;
  }

  async stop() {
    try { await this.m.send("Marionette:Quit", { flags: ["eForceQuit"] }); } catch {}
    await waitForExit(this.process);
    this.process.kill();
  }
}

// MARK: Chromium (DevTools protocol)

class ChromiumDriver {
  constructor(app) { this.app = app; }

  async start() {
    // A copy with host access standing in for the activeTab grant; same key, so the same id.
    const extension = path.join(scratch, "extension");
    fs.cpSync(extensionSource, extension, { recursive: true });
    const manifest = JSON.parse(fs.readFileSync(path.join(extension, "manifest.json")));
    manifest.host_permissions = ["<all_urls>"];
    fs.writeFileSync(path.join(extension, "manifest.json"), JSON.stringify(manifest));
    const profile = path.join(scratch, "chromium-profile");
    // With --user-data-dir, Chromium looks for user-level hosts in <profile>/NativeMessagingHosts.
    fs.mkdirSync(path.join(profile, "NativeMessagingHosts"), { recursive: true });
    const installed = path.join(home, "Library/Application Support/Google/Chrome for Testing/NativeMessagingHosts/app.nokren.browser.json");
    fs.copyFileSync(installed, path.join(profile, "NativeMessagingHosts/app.nokren.browser.json"));
    const binary = path.join(this.app, "Contents/MacOS/Google Chrome for Testing");
    this.process = spawn(binary, ["--headless=new", `--user-data-dir=${profile}`, "--remote-debugging-port=9334", `--load-extension=${extension}`,
      `--disable-extensions-except=${extension}`, "--no-first-run", "--no-default-browser-check", "about:blank"], { env: { ...process.env, ...browserEnv }, stdio: "ignore" });
    let version;
    for (let attempt = 0; attempt < 100 && !version; attempt++) {
      try { version = await (await fetch("http://127.0.0.1:9334/json/version")).json(); } catch { await sleep(200); }
    }
    assert(version, "Chromium's debugging port didn't come up");
    this.socket = new WebSocket(version.webSocketDebuggerUrl);
    this.waiting = new Map();
    this.next = 1;
    this.socket.onmessage = (event) => {
      const message = JSON.parse(event.data);
      const waiter = this.waiting.get(message.id);
      if (!waiter) return;
      this.waiting.delete(message.id);
      message.error ? waiter.reject(new Error(message.error.message)) : waiter.resolve(message.result);
    };
    await new Promise((resolve) => { this.socket.onopen = resolve; });
    this.base = "chrome-extension://jhpifcmdlajomioodlgboeipgonbcfel";
    // The service worker registers the extension; wait until it is there.
    for (let attempt = 0; attempt < 50; attempt++) {
      const { targetInfos } = await this.send("Target.getTargets");
      if (targetInfos.some((target) => target.url.startsWith(this.base))) break;
      await sleep(200);
    }
  }

  send(method, params = {}, sessionId) {
    const id = this.next++;
    this.socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
    return new Promise((resolve, reject) => this.waiting.set(id, { resolve, reject }));
  }

  async openPopupFor(url) {
    await this.send("Target.createTarget", { url });
    await sleep(4000);
    // Ask the extension for the tab's id, then aim the popup page at it.
    const { targetId } = await this.send("Target.createTarget", { url: `${this.base}/popup.html` });
    const { sessionId } = await this.send("Target.attachToTarget", { targetId, flatten: true });
    this.session = sessionId;
    await sleep(1000);
    // A slow first load has no URL yet; without its id the popup would act on its own tab, where every action is off.
    // about: pages hide their URL from the extension, so for them that fallback is the test.
    const web = url.startsWith("http");
    let id;
    for (let attempt = 0; attempt < 40; attempt++) {
      id = await this.eval(`const [tab] = await chrome.tabs.query({ url: ${JSON.stringify(url.split("#")[0])} }); return tab?.id ?? (await chrome.tabs.query({})).find((t) => t.url?.startsWith(${JSON.stringify(new URL(url).origin)}))?.id;`);
      if (id !== undefined || !web) break;
      await sleep(500);
    }
    assert(id !== undefined || !web, `no tab with ${url}`);
    await this.send("Page.navigate", { url: `${this.base}/popup.html?tab=${id}` }, sessionId);
    await sleep(1500);
  }

  async eval(body) {
    const { result, exceptionDetails } = await this.send("Runtime.evaluate", {
      expression: `(async () => { ${body} })()`, awaitPromise: true, returnByValue: true,
    }, this.session);
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    return result.value;
  }

  async stop() {
    try { await this.send("Browser.close"); } catch {}
    await waitForExit(this.process);
    this.process.kill();
  }
}

// MARK: Scenario

async function waitForJob(driver, predicate, seconds) {
  for (let elapsed = 0; elapsed < seconds; elapsed += 1) {
    const jobs = await driver.eval(`return (await Nokren.request("job.list")).jobs;`);
    const job = jobs.find(predicate);
    if (job && ["succeeded", "failed", "cancelled"].includes(job.state)) return job;
    await sleep(1000);
  }
  throw new Error(`no finished job after ${seconds} s`);
}

async function clickAction(driver, id) {
  await driver.eval(`
    for (let i = 0; i < 50 && document.getElementById(${JSON.stringify(id)}).disabled; i++) await new Promise((r) => setTimeout(r, 100));
    const button = document.getElementById(${JSON.stringify(id)});
    if (button.hidden || button.disabled) throw new Error(${JSON.stringify(id)} + " is not available: " + document.getElementById("status").textContent);
    button.click();
    return true;`);
}

async function statusAfterAction(driver) {
  return driver.eval(`
    for (let i = 0; i < 600; i++) {
      const status = document.getElementById("status");
      if (status.classList.contains("success") || status.classList.contains("error")) return { text: status.textContent, error: status.classList.contains("error") };
      await new Promise((r) => setTimeout(r, 100));
    }
    return { text: "timeout", error: true };`);
}

function downloads(name) {
  const folder = path.join(home, "Downloads");
  return path.join(folder, name);
}

async function scenario(driver) {
  await check("connects to the native host and the app", async () => {
    await driver.openPopupFor("https://example.com/?utm_source=nokren-e2e&utm_campaign=test&id=7");
    const hello = await driver.eval(`return await Nokren.request("app.hello", { versions: [1] });`);
    assert(hello.version === 1, JSON.stringify(hello));
    return `app ${hello.app}, protocol ${hello.version}`;
  });

  if (isolatedHome) await check("clean link without copying", async () => {
    const result = await driver.eval(`return await Nokren.request("link.clean", { links: ["https://example.com/?utm_source=nokren-e2e&id=7"], copy: false });`);
    assert(result.links?.[0]?.cleaned === "https://example.com/?id=7", JSON.stringify(result));
    return result.links[0].status;
  });
  else await check("copy clean link (popup button → clipboard)", async () => {
    execFileSync("pbcopy", { input: "before" });
    await clickAction(driver, "action-clean");
    const status = await statusAfterAction(driver);
    assert(!status.error, status.text);
    const clipboard = execFileSync("pbpaste").toString();
    assert(clipboard === "https://example.com/?id=7", `clipboard: ${clipboard}`);
    return status.text;
  });

  await check("save a real article as Markdown", async () => {
    await driver.openPopupFor("https://en.wikipedia.org/wiki/Tide");
    await clickAction(driver, "action-article");
    const status = await statusAfterAction(driver);
    assert(!status.error, status.text);
    const job = await waitForJob(driver, (candidate) => candidate.kind === "article", 60);
    assert(job.state === "succeeded", `${job.state}: ${job.message}`);
    const file = downloads(job.output);
    const markdown = fs.readFileSync(file, "utf8");
    outputs.push(file);
    assert(markdown.startsWith("# Tide"), markdown.slice(0, 80));
    assert(markdown.includes("<https://en.wikipedia.org/wiki/Tide>"), "source link missing");
    assert(/## .*(Characteristics|History|Physics|Forces)/.test(markdown), "section headings missing");
    assert(!/<script|function\s*\(|Jump to content|Toggle the table of contents/.test(markdown), "page chrome leaked");
    return `${job.output}, ${job.message}, ${markdown.length} chars`;
  });

  await check("send the PDF in the current tab (browser fetch → upload)", async () => {
    await driver.openPopupFor("https://www.ecma-international.org/wp-content/uploads/ECMA-404_2nd_edition_december_2017.pdf");
    await clickAction(driver, "action-pdf");
    const status = await statusAfterAction(driver);
    assert(!status.error, status.text);
    const job = await waitForJob(driver, (candidate) => candidate.kind === "document", 120);
    assert(job.state === "succeeded", `${job.state}: ${job.message}`);
    const file = downloads(job.output);
    outputs.push(file);
    const content = fs.statSync(file).isDirectory() ? fs.readFileSync(path.join(file, "document.md"), "utf8") : fs.readFileSync(file, "utf8");
    assert(content.includes("<!-- page 1 -->") && /JSON/.test(content), content.slice(0, 120));
    return `${job.output} (${status.text})`;
  });

  await check("PDF link fetched by Nokren itself (context-menu path)", async () => {
    const result = await driver.eval(`return await Nokren.request("document.convert", { url: "https://arxiv.org/pdf/1706.03762v7.pdf" });`);
    const job = await waitForJob(driver, (candidate) => candidate.id === result.job.id, 180);
    assert(job.state === "succeeded", `${job.state}: ${job.message}`);
    const file = downloads(job.output);
    outputs.push(file);
    const content = fs.statSync(file).isDirectory() ? fs.readFileSync(path.join(file, "document.md"), "utf8") : fs.readFileSync(file, "utf8");
    assert(/Attention Is All You Need/i.test(content), content.slice(0, 120));
    return job.output;
  });

  await check("send a video page to the downloader", async () => {
    await driver.openPopupFor("https://www.youtube.com/watch?v=jNQXAC9IVRw");
    await clickAction(driver, "action-video");
    const status = await statusAfterAction(driver);
    assert(!status.error, status.text);
    const job = await waitForJob(driver, (candidate) => candidate.kind === "download", 240);
    assert(job.state === "succeeded", `${job.state}: ${job.message}`);
    const file = downloads(job.output);
    assert(fs.statSync(file).size > 100_000, "file too small");
    outputs.push(file);
    return `${job.output}, ${fs.statSync(file).size} bytes`;
  });

  await check("cancel a running download", async () => {
    const result = await driver.eval(`return await Nokren.request("media.download", { url: "https://www.youtube.com/watch?v=aqz-KE-bpKQ", kind: "video" });`);
    await sleep(3000);
    await driver.eval(`return await Nokren.request("job.cancel", { job: ${JSON.stringify(result.job.id)} });`);
    const job = await waitForJob(driver, (candidate) => candidate.id === result.job.id, 30);
    assert(job.state === "cancelled", job.state);
    return job.state;
  });

  await check("malformed and unsafe requests are refused", async () => {
    const replies = await driver.eval(`
      const host = "app.nokren.browser";
      const send = (message) => Nokren.api.runtime.sendNativeMessage(host, message);
      return [
        await send({ v: 1, id: "m1", op: "media.download", params: { url: "file:///etc/passwd" } }),
        await send({ v: 1, id: "m2", op: "media.download", params: { url: "http://192.168.1.1/admin" } }),
        await send({ v: 1, id: "m3", op: "shell.run", params: { command: "id" } }),
        await send({ hello: "world" }),
        await send({ v: 9, id: "m5", op: "app.hello" }),
        await send({ v: 1, id: "m6", op: "job.reveal", params: { job: "00000000-0000-0000-0000-000000000000" } }),
      ].map((reply) => reply.error?.code ?? "accepted");`);
    assert(JSON.stringify(replies) === JSON.stringify(["unsupportedURL", "unsupportedURL", "badRequest", "badRequest", "unsupportedVersion", "notFound"]), JSON.stringify(replies));
    return replies.join(", ");
  });

  await check("an interrupted upload leaves nothing staged", async () => {
    const before = fs.existsSync(staging) ? fs.readdirSync(staging).length : 0;
    await driver.eval(`
      const connection = new Nokren.Connection();
      const { upload } = await connection.request("document.upload.begin", { url: "https://example.com/big.pdf", name: "big.pdf", bytes: 2000000 });
      const chunk = new Uint8Array(524288); chunk.set(new TextEncoder().encode("%PDF-1.7\\n"));
      await connection.request("document.upload.chunk", { upload, offset: 0, data: Nokren.base64(chunk) });
      connection.close();
      return true;`);
    await sleep(1500);
    const after = fs.existsSync(staging) ? fs.readdirSync(staging).length : 0;
    assert(after <= before, `staging folders: before ${before}, after ${after}`);
    return `staging folders: ${after}`;
  });

  await check("pages that aren't on the web disable the actions", async () => {
    await driver.openPopupFor("about:blank");
    const state = await driver.eval(`return { disabled: [...document.querySelectorAll(".actions button:not([hidden])")].every((b) => b.disabled), host: document.getElementById("page-host").textContent };`);
    assert(state.disabled, JSON.stringify(state));
    return state.host;
  });
}

const driver = browserName === "chromium" ? new ChromiumDriver(process.argv[3]) : new FirefoxDriver();
try {
  await driver.start();
  await scenario(driver);
} catch (error) {
  record("harness", false, error.stack ?? error.message);
} finally {
  await driver.stop();
  // Helper processes (crashpad, GPU) can outlive the browser by a moment.
  fs.rmSync(scratch, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 });
}
console.log(`\n${results.filter((result) => result.ok).length}/${results.length} passed in ${browserName}`);
if (outputs.length) console.log(`Files written:\n${[...new Set(outputs)].map((file) => `  ${file}`).join("\n")}`);
process.exit(results.every((result) => result.ok) ? 0 : 1);
