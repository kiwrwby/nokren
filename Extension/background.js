// Context menu actions. Each runs only on the user's click and talks to Nokren once.
"use strict";

if (typeof importScripts === "function" && !globalThis.Nokren) importScripts("native.js");

const { api, request, linksIn, isWebURL } = globalThis.Nokren;

const MENUS = [
  { id: "clean-link", title: "Copy Clean Link", contexts: ["link"] },
  { id: "clean-selection", title: "Copy Clean Links from Selection", contexts: ["selection"] },
  { id: "download", title: "Download with Nokren", contexts: ["link", "video", "audio"] },
  { id: "convert-pdf", title: "Convert PDF to Markdown", contexts: ["link"],
    targetUrlPatterns: ["*://*/*.pdf", "*://*/*.pdf?*", "*://*/*.PDF", "*://*/*.PDF?*"] },
  { id: "save-article", title: "Save Page as Markdown", contexts: ["page"] },
];

api.runtime.onInstalled.addListener(async () => {
  await api.contextMenus.removeAll();
  for (const menu of MENUS) api.contextMenus.create(menu);
});

// Feedback without a window: a short badge on the toolbar button, the reason in its tooltip.
async function flash(tabId, ok, message) {
  const text = ok ? "✓" : "!";
  try {
    await api.action.setBadgeBackgroundColor({ color: ok ? "#2e7d32" : "#c62828", tabId });
    await api.action.setBadgeText({ text, tabId });
    await api.action.setTitle({ title: message ? `Nokren — ${message}` : "Nokren", tabId });
    setTimeout(() => {
      api.action.setBadgeText({ text: "", tabId }).catch(() => {});
      api.action.setTitle({ title: "Nokren", tabId }).catch(() => {});
    }, ok ? 2500 : 8000);
  } catch {
    // The tab may be gone; nothing to show it on.
  }
}

// The page's HTML as rendered, read only on this click (activeTab). Page content is untrusted
// data: it is sent to Nokren as text and parsed there, never evaluated here.
async function capturePage(tabId) {
  const [result] = await api.scripting.executeScript({
    target: { tabId },
    func: () => ({ html: document.documentElement.outerHTML, title: document.title, url: location.href }),
  });
  return result?.result;
}

api.contextMenus.onClicked.addListener(async (info, tab) => {
  const tabId = tab?.id;
  try {
    switch (info.menuItemId) {
      case "clean-link": {
        const result = await request("link.clean", { links: [info.linkUrl], copy: true });
        await flash(tabId, true, `Copied ${result.links?.[0]?.cleaned ?? "link"}`);
        break;
      }
      case "clean-selection": {
        const links = linksIn(info.selectionText);
        if (links.length === 0) throw new Error("The selection has no web links.");
        await request("link.clean", { links, copy: true });
        await flash(tabId, true, links.length === 1 ? "Copied the clean link" : `Copied ${links.length} clean links`);
        break;
      }
      case "download": {
        const url = info.srcUrl && isWebURL(info.srcUrl) ? info.srcUrl : info.linkUrl;
        await request("media.download", { url, kind: info.mediaType === "audio" ? "audio" : "video" });
        await flash(tabId, true, "Downloading in Nokren");
        break;
      }
      case "convert-pdf": {
        await request("document.convert", { url: info.linkUrl });
        await flash(tabId, true, "Converting in Nokren");
        break;
      }
      case "save-article": {
        const page = await capturePage(tabId);
        if (!page?.html) throw new Error("This page can't be read.");
        await request("article.save", { url: page.url, title: page.title, html: page.html });
        await flash(tabId, true, "Saving as Markdown in Nokren");
        break;
      }
    }
  } catch (error) {
    await flash(tabId, false, error?.message ?? "Nokren couldn't do that.");
  }
});
