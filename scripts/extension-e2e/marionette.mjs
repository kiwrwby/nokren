// Minimal Marionette client (Firefox's built-in automation protocol): length-prefixed JSON over TCP.
// Enough to install a temporary add-on, open tabs and run scripts. No dependencies.
import net from "node:net";

export class Marionette {
  static async connect(port = 2828, attempts = 100) {
    for (let attempt = 0; attempt < attempts; attempt++) {
      try {
        const client = new Marionette();
        await client.#open(port);
        return client;
      } catch {
        await new Promise((resolve) => setTimeout(resolve, 200));
      }
    }
    throw new Error("Marionette didn't come up");
  }

  #socket;
  #buffer = Buffer.alloc(0);
  #waiting = new Map();
  #next = 1;
  #hello;

  #open(port) {
    return new Promise((resolve, reject) => {
      this.#socket = net.connect(port, "127.0.0.1");
      this.#socket.once("error", reject);
      this.#hello = resolve;
      this.#socket.on("data", (chunk) => this.#receive(chunk));
    });
  }

  #receive(chunk) {
    this.#buffer = Buffer.concat([this.#buffer, chunk]);
    for (;;) {
      const colon = this.#buffer.indexOf(":");
      if (colon < 0) return;
      const length = Number(this.#buffer.subarray(0, colon).toString());
      if (this.#buffer.length < colon + 1 + length) return;
      const message = JSON.parse(this.#buffer.subarray(colon + 1, colon + 1 + length).toString());
      this.#buffer = this.#buffer.subarray(colon + 1 + length);
      if (!Array.isArray(message)) {
        this.#hello?.(message);
        this.#hello = null;
        continue;
      }
      const [, id, error, result] = message;
      const waiter = this.#waiting.get(id);
      this.#waiting.delete(id);
      if (error) waiter?.reject(new Error(`${error.error}: ${error.message}`));
      else waiter?.resolve(result);
    }
  }

  send(command, parameters = {}) {
    const id = this.#next++;
    const body = JSON.stringify([0, id, command, parameters]);
    this.#socket.write(`${Buffer.byteLength(body)}:${body}`);
    return new Promise((resolve, reject) => this.#waiting.set(id, { resolve, reject }));
  }

  async script(source, args = [], timeout = 120000) {
    const result = await this.send("WebDriver:ExecuteAsyncScript", { script: source, args, scriptTimeout: timeout });
    return result?.value;
  }

  close() {
    this.#socket.destroy();
  }
}
