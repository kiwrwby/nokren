// Context menu actions. Each runs only on the user's click and talks to Nokren once.
"use strict";

if (typeof importScripts === "function" && !globalThis.Nokren) importScripts("native.js");

const { api, t, request, linksIn, isWebURL } = globalThis.Nokren;

const MENUS = [
  { id: "clean-link", title: t("copyCleanLink"), contexts: ["link"] },
  { id: "clean-selection", title: t("menuCleanSelection"), contexts: ["selection"] },
  { id: "download", title: t("menuDownload"), contexts: ["link", "video", "audio"] },
  { id: "convert-pdf", title: t("convertPdfToMarkdown"), contexts: ["link"],
    targetUrlPatterns: ["*://*/*.pdf", "*://*/*.pdf?*", "*://*/*.PDF", "*://*/*.PDF?*"] },
  { id: "save-article", title: t("savePageAsMarkdown"), contexts: ["page"] },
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
        const cleaned = result.links?.[0]?.cleaned;
        await flash(tabId, true, cleaned ? t("copiedLinkValue", cleaned) : t("copiedCleanLink"));
        break;
      }
      case "clean-selection": {
        const links = linksIn(info.selectionText);
        if (links.length === 0) throw new Error(t("selectionHasNoLinks"));
        await request("link.clean", { links, copy: true });
        await flash(tabId, true, links.length === 1 ? t("copiedCleanLink") : t("copiedCleanLinks", links.length.toLocaleString(api.i18n.getUILanguage())));
        break;
      }
      case "download": {
        const url = info.srcUrl && isWebURL(info.srcUrl) ? info.srcUrl : info.linkUrl;
        await request("media.download", { url, kind: info.mediaType === "audio" ? "audio" : "video" });
        await flash(tabId, true, t("flashDownloading"));
        break;
      }
      case "convert-pdf": {
        await request("document.convert", { url: info.linkUrl });
        await flash(tabId, true, t("flashConverting"));
        break;
      }
      case "save-article": {
        const page = await capturePage(tabId);
        if (!page?.html) throw new Error(t("pageUnreadable"));
        await request("article.save", { url: page.url, title: page.title, html: page.html });
        await flash(tabId, true, t("flashSaving"));
        break;
      }
    }
  } catch (error) {
    await flash(tabId, false, error?.message ?? t("genericFailure"));
  }
});
