// Native messaging client for the Nokren app (protocol v1, docs/browser-extension.md).
// Shared by the background script and the popup. Nothing here keeps or sends browsing data on its own:
// every call is made in answer to a click.
"use strict";

(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  const HOST = "app.nokren.browser";
  let counter = 0;

  class NokrenError extends Error {
    constructor(code, message) {
      super(message);
      this.code = code;
    }
  }

  // Strings come from _locales in the browser's language; text from the app arrives in the app's language.
  const t = (name, ...substitutions) => api.i18n.getMessage(name, substitutions.map(String));

  const nextId = () => `${Date.now().toString(36)}-${(++counter).toString(36)}`;

  // Browsers report a missing or refused host with their own wording; turn it into what to do.
  function hostError(message) {
    const text = String(message ?? "");
    if (/not found|no such native application|not installed|access .* forbidden|forbidden/i.test(text)) {
      return new NokrenError("notInstalled", t("notInstalled"));
    }
    if (/exited|disconnected|closed/i.test(text)) {
      return new NokrenError("appUnavailable", t("stoppedResponding"));
    }
    return new NokrenError("appUnavailable", text || t("cantReach"));
  }

  function unwrap(reply) {
    if (!reply || typeof reply !== "object") throw new NokrenError("appUnavailable", t("noAnswer"));
    if (reply.ok) return reply.result ?? {};
    throw new NokrenError(reply.error?.code ?? "failed", reply.error?.message ?? t("genericFailure"));
  }

  // One request, one host process: for the background script's context-menu actions.
  async function request(op, params = {}) {
    let reply;
    try {
      reply = await api.runtime.sendNativeMessage(HOST, { v: 1, id: nextId(), op, params });
    } catch (error) {
      throw hostError(error?.message);
    }
    return unwrap(reply);
  }

  // A long-lived port: for the popup, which also wants job events while it is open.
  class Connection {
    constructor(onEvent, onClose) {
      this.pending = new Map();
      this.closed = false;
      this.port = api.runtime.connectNative(HOST);
      this.port.onMessage.addListener((message) => {
        if (message?.event === "job") {
          onEvent?.(message.job);
          return;
        }
        const waiter = this.pending.get(message?.id);
        // Errors the app couldn't tie to a request (oversized or broken frames) carry an empty id.
        if (!waiter && message?.ok === false && message?.id === "") {
          for (const [, other] of this.pending) other.reject(new NokrenError(message.error?.code, message.error?.message));
          this.pending.clear();
          return;
        }
        if (!waiter) return;
        this.pending.delete(message.id);
        try {
          waiter.resolve(unwrap(message));
        } catch (error) {
          waiter.reject(error);
        }
      });
      this.port.onDisconnect.addListener((port) => {
        this.closed = true;
        const error = hostError((port?.error ?? api.runtime.lastError)?.message);
        for (const [, waiter] of this.pending) waiter.reject(error);
        this.pending.clear();
        onClose?.(error);
      });
    }

    request(op, params = {}) {
      if (this.closed) return Promise.reject(new NokrenError("appUnavailable", t("connectionClosed")));
      const id = nextId();
      return new Promise((resolve, reject) => {
        this.pending.set(id, { resolve, reject });
        try {
          this.port.postMessage({ v: 1, id, op, params });
        } catch (error) {
          this.pending.delete(id);
          reject(hostError(error?.message));
        }
      });
    }

    close() {
      this.closed = true;
      this.port.disconnect();
    }
  }

  // Links in a selection: http(s) only, trailing punctuation trimmed, at most the protocol's 50.
  function linksIn(text) {
    const found = String(text ?? "").match(/https?:\/\/[^\s<>"'`]+/gi) ?? [];
    return [...new Set(found.map((link) => link.replace(/[).,;:!?\]}>]+$/, "")))].slice(0, 50);
  }

  function isWebURL(url) {
    try {
      const parsed = new URL(url);
      return parsed.protocol === "http:" || parsed.protocol === "https:";
    } catch {
      return false;
    }
  }

  function looksLikePDF(url) {
    try {
      return /\.pdf$/i.test(new URL(url).pathname);
    } catch {
      return false;
    }
  }

  // Base64 without spreading a 512 KB array onto the call stack.
  function base64(bytes) {
    let binary = "";
    for (let index = 0; index < bytes.length; index += 0x8000) {
      binary += String.fromCharCode.apply(null, bytes.subarray(index, index + 0x8000));
    }
    return btoa(binary);
  }

  globalThis.Nokren = { api, t, request, Connection, NokrenError, linksIn, isWebURL, looksLikePDF, base64, CHUNK: 512 * 1024, MAX_UPLOAD: 200 * 1024 * 1024 };
})();
