"use strict";

const { api, Connection, NokrenError, isWebURL, looksLikePDF, base64, CHUNK, MAX_UPLOAD } = globalThis.Nokren;

const $ = (id) => document.getElementById(id);
const status = $("status");
const jobs = new Map();
let tab;
let connection;

function say(message, kind = "") {
  status.textContent = message ?? "";
  status.className = `status ${kind}`;
}

const actionButtons = () => [...document.querySelectorAll(".actions button:not([hidden])")];

function busy(on) {
  for (const button of actionButtons()) button.disabled = on || button.dataset.unavailable === "true";
}

// The current tab, readable because opening this popup grants activeTab. Opened as a page with
// `?tab=<id>` (the end-to-end tests), it acts on that tab; web pages can't open extension pages.
async function loadTab() {
  const pinned = Number(new URLSearchParams(location.search).get("tab"));
  [tab] = pinned ? [await api.tabs.get(pinned)] : await api.tabs.query({ active: true, currentWindow: true });
  const url = tab?.url ?? "";
  $("page-title").textContent = tab?.title || "Nokren";
  try {
    $("page-host").textContent = isWebURL(url) ? new URL(url).host : "This page can't be sent to Nokren";
  } catch {
    $("page-host").textContent = "";
  }
  const web = isWebURL(url);
  // A ".pdf" path, or a document the browser says is a PDF (arXiv-style links have no extension).
  let pdf = web && looksLikePDF(url);
  if (web && !pdf) {
    try {
      const [probe] = await api.scripting.executeScript({ target: { tabId: tab.id }, func: () => document.contentType });
      pdf = probe?.result === "application/pdf";
    } catch {
      // Built-in PDF viewers and restricted pages refuse scripts; the path is all there is to go on.
    }
  }
  $("action-pdf").hidden = !pdf;
  $("action-article").hidden = pdf;
  for (const button of actionButtons()) button.dataset.unavailable = String(!web);
  busy(false);
}

function connect() {
  connection = new Connection(
    (job) => {
      jobs.set(job.id, job);
      renderJobs();
    },
    (error) => {
      // Closing the popup also closes the port; only a live popup reports it.
      say(error.message, "error");
      busy(true);
    },
  );
  return connection;
}

async function start() {
  await loadTab();
  connect();
  try {
    await connection.request("app.hello", { versions: [1] });
    await connection.request("job.subscribe");
    const result = await connection.request("job.list");
    for (const job of result.jobs ?? []) jobs.set(job.id, job);
    renderJobs();
  } catch (error) {
    say(error.message, "error");
    busy(true);
  }
}

// MARK: Actions

async function run(action) {
  const url = tab?.url;
  if (!isWebURL(url)) return;
  busy(true);
  say("");
  try {
    switch (action) {
      case "clean": {
        const result = await connection.request("link.clean", { links: [url], copy: true });
        const link = result.links?.[0];
        say(link?.status === "cleaned" ? `Copied: ${link.cleaned}` : "Copied; the link had nothing to remove.", "success");
        break;
      }
      case "video":
      case "audio":
        track(await connection.request("media.download", { url, kind: action }));
        say("Downloading in Nokren.", "success");
        break;
      case "article": {
        const [result] = await api.scripting.executeScript({
          target: { tabId: tab.id },
          func: () => ({ html: document.documentElement.outerHTML, title: document.title, url: location.href }),
        });
        const page = result?.result;
        if (!page?.html) throw new NokrenError("failed", "This page can't be read.");
        if (new Blob([page.html]).size > 10 * 1024 * 1024) throw new NokrenError("tooLarge", "The page is larger than 10 MB.");
        track(await connection.request("article.save", { url: page.url, title: page.title, html: page.html }));
        say("Saving as Markdown in Nokren.", "success");
        break;
      }
      case "pdf":
        await sendPDF(url);
        break;
    }
  } catch (error) {
    say(error.message ?? "Nokren couldn't do that.", "error");
  } finally {
    if (!connection.closed) busy(false);
  }
}

// The PDF this tab shows, fetched by the browser (so a signed-in PDF works) and streamed to Nokren.
// Cookies stay in the browser; Nokren receives only the file. If the browser can't fetch it, Nokren
// fetches the link itself, without any session.
async function sendPDF(url) {
  let bytes;
  try {
    say("Reading the PDF…");
    const response = await fetch(url, { credentials: "include" });
    if (!response.ok) throw new Error(String(response.status));
    const length = Number(response.headers.get("content-length") ?? 0);
    if (length > MAX_UPLOAD) throw new NokrenError("tooLarge", "PDFs over 200 MB can't be sent from the browser.");
    bytes = new Uint8Array(await response.arrayBuffer());
  } catch (error) {
    if (error instanceof NokrenError) throw error;
    track(await connection.request("document.convert", { url }));
    say("Nokren is fetching and converting the PDF.", "success");
    return;
  }
  if (bytes.length > MAX_UPLOAD) throw new NokrenError("tooLarge", "PDFs over 200 MB can't be sent from the browser.");
  const name = decodeURIComponent(new URL(url).pathname.split("/").pop() || "document.pdf");
  const { upload } = await connection.request("document.upload.begin", { url, name, bytes: bytes.length });
  for (let offset = 0; offset < bytes.length; offset += CHUNK) {
    say(`Sending the PDF… ${Math.round((offset / bytes.length) * 100)}%`);
    await connection.request("document.upload.chunk", { upload, offset, data: base64(bytes.subarray(offset, offset + CHUNK)) });
  }
  track(await connection.request("document.upload.finish", { upload }));
  say("Converting the PDF in Nokren.", "success");
}

function track(result) {
  if (result?.job) jobs.set(result.job.id, result.job);
  renderJobs();
}

// MARK: Jobs

const STATE = { queued: "Waiting", running: "", succeeded: "Done", failed: "Failed", cancelled: "Cancelled" };

function detail(job) {
  if (job.state === "running") {
    const percent = typeof job.fraction === "number" ? ` ${Math.round(job.fraction * 100)}%` : "";
    return `${job.phase ?? "Working"}${percent}`;
  }
  if (job.state === "succeeded") return job.output ? `${job.output}${job.outputs > 1 ? ` + ${job.outputs - 1} more` : ""}` : "Done";
  if (job.state === "failed") return job.message ?? "Failed";
  return STATE[job.state] ?? job.state;
}

function button(label, onClick, description) {
  const element = document.createElement("button");
  element.type = "button";
  element.textContent = label;
  element.setAttribute("aria-label", description);
  element.addEventListener("click", onClick);
  return element;
}

async function jobAction(op, job) {
  try {
    await connection.request(op, { job: job.id });
  } catch (error) {
    say(error.message, "error");
  }
}

function renderJobs() {
  const list = $("jobs");
  const ordered = [...jobs.values()].reverse().slice(0, 5);
  $("jobs-section").hidden = ordered.length === 0;
  list.replaceChildren(...ordered.map((job) => {
    const item = document.createElement("li");
    item.className = `job ${job.state}`;
    const title = document.createElement("div");
    title.className = "job-title";
    title.textContent = job.title;
    const info = document.createElement("div");
    info.className = "job-detail";
    info.textContent = detail(job);
    const buttons = document.createElement("div");
    buttons.className = "job-buttons";
    if (job.state === "succeeded" && job.outputs > 0) {
      buttons.append(button("Open", () => jobAction("job.open", job), `Open ${job.output ?? job.title}`));
      buttons.append(button("Show", () => jobAction("job.reveal", job), `Show ${job.output ?? job.title} in Finder`));
    } else if (job.state === "running" || job.state === "queued") {
      buttons.append(button("Cancel", () => jobAction("job.cancel", job), `Cancel ${job.title}`));
    }
    item.append(title, buttons);
    if (job.state === "running") {
      const bar = document.createElement("progress");
      bar.max = 1;
      if (typeof job.fraction === "number") bar.value = job.fraction;
      bar.setAttribute("aria-label", `${job.title} progress`);
      item.append(bar);
    }
    item.append(info);
    return item;
  }));
}

// MARK: Keyboard: arrows move between actions, Escape closes.

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    window.close();
    return;
  }
  if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
  const buttons = actionButtons().filter((element) => !element.disabled);
  if (buttons.length === 0) return;
  const index = buttons.indexOf(document.activeElement);
  const next = event.key === "ArrowDown" ? (index + 1) % buttons.length : (index - 1 + buttons.length) % buttons.length;
  buttons[index === -1 ? 0 : next].focus();
  event.preventDefault();
});

for (const element of document.querySelectorAll(".actions button")) {
  element.addEventListener("click", () => run(element.dataset.action));
}

start().then(() => actionButtons().find((element) => !element.disabled)?.focus());
