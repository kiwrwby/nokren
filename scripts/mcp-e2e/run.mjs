// End-to-end check of `nokren mcp serve` with an independent client: plain JSON-RPC over the real
// binary's stdin/stdout, no MCP SDK. Real files, real engines, outputs verified on disk.
//
//   node scripts/mcp-e2e/run.mjs [path/to/nokren] [--network]
//
// Default binary: .build/debug/nokren. Everything is written into a new temporary folder, which is the
// server's only root and is removed at the end (only that folder). --network adds a real YouTube download.
// Needs ffmpeg/ffprobe and, for transcription, a downloaded `small` or `base` model (else that step is
// reported as skipped).
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const repo = path.resolve(import.meta.dirname, "../..");
const args = process.argv.slice(2);
const network = args.includes("--network");
const binary = path.resolve(args.find((a) => !a.startsWith("--")) ?? path.join(repo, ".build/debug/nokren"));
const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "nokren-mcp-e2e-")));
const results = [];
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function record(name, ok, detail = "") {
  results.push({ name, ok, detail });
  console.log(`${ok === null ? "SKIP" : ok ? "PASS" : "FAIL"}  ${name}${detail ? `  — ${detail}` : ""}`);
}

const META = {
  "io.modelcontextprotocol/protocolVersion": "2026-07-28",
  "io.modelcontextprotocol/clientInfo": { name: "nokren-mcp-e2e", version: "1" },
  "io.modelcontextprotocol/clientCapabilities": {},
};

class Client {
  constructor({ modern = true, roots = [root] } = {}) {
    this.modern = modern;
    this.next = 1;
    this.pending = new Map();
    this.stdoutLines = [];
    this.badLines = [];
    this.stderr = "";
    this.proc = spawn(binary, ["mcp", "serve", ...roots.flatMap((r) => ["--root", r])], { cwd: root, stdio: ["pipe", "pipe", "pipe"] });
    this.exited = new Promise((resolve) => this.proc.on("exit", (code, signal) => resolve({ code, signal })));
    let buffer = "";
    this.proc.stdout.on("data", (chunk) => {
      buffer += chunk;
      let index;
      while ((index = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, index);
        buffer = buffer.slice(index + 1);
        this.stdoutLines.push(line);
        let message;
        try { message = JSON.parse(line); } catch { this.badLines.push(line); continue; }
        if (message.jsonrpc !== "2.0") this.badLines.push(line);
        const waiter = this.pending.get(message.id);
        if (waiter) { this.pending.delete(message.id); waiter(message); }
      }
    });
    this.proc.stderr.on("data", (chunk) => { this.stderr += chunk; });
  }

  send(message) { this.proc.stdin.write(JSON.stringify(message) + "\n"); }

  request(method, params = {}, { timeout = 60_000 } = {}) {
    const id = this.next++;
    const body = this.modern ? { _meta: META, ...params } : params;
    this.send({ jsonrpc: "2.0", id, method, params: body });
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error(`${method} timed out`)); }, timeout);
      this.pending.set(id, (message) => { clearTimeout(timer); resolve(message); });
    });
  }

  async call(name, args, options) {
    const reply = await this.request("tools/call", { name, arguments: args }, options);
    if (reply.error) throw new Error(`${name}: ${reply.error.message}`);
    return reply.result;
  }

  async initialize(version = "2025-06-18") {
    const reply = await this.request("initialize", { protocolVersion: version, capabilities: {}, clientInfo: { name: "e2e", version: "1" } });
    this.send({ jsonrpc: "2.0", method: "notifications/initialized" });
    return reply;
  }

  async waitForJob(result, seconds = 300) {
    let status = result.structuredContent;
    const deadline = Date.now() + seconds * 1000;
    while (status.state === "queued" || status.state === "running") {
      if (Date.now() > deadline) throw new Error(`job ${status.job_id} still ${status.state}`);
      status = (await this.call("nokren_job_status", { job_id: status.job_id, wait_seconds: 30 }, { timeout: 40_000 })).structuredContent;
    }
    return status;
  }

  async close() {
    this.proc.stdin.end();
    return this.exited;
  }
}

const sh = (cmd, cmdArgs) => execFileSync(cmd, cmdArgs, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
const probe = (file) => JSON.parse(sh("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name,codec_type,width,height:format=duration", "-of", "json", file]));
const childProcessesOf = (pid) => { try { return sh("pgrep", ["-P", String(pid)]).trim().split("\n").filter(Boolean); } catch { return []; } };
const tempLeftovers = (dir) => fs.readdirSync(dir).filter((name) => name.startsWith(".nokren-"));

function fixtures() {
  sh("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=1600x900:duration=1", "-frames:v", "1", path.join(root, "photo.png")]);
  sh("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=duration=4:size=640x360:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:duration=4",
    "-c:v", "libx264", "-c:a", "aac", "-shortest", path.join(root, "clip.mp4")]);
  sh("ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=duration=300:size=1920x1080:rate=30", "-f", "lavfi", "-i", "sine=duration=300",
    "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", path.join(root, "long.mp4")]);
  sh("say", ["-o", path.join(root, "speech.aiff"), "The meeting starts at nine thirty tomorrow, in room four."]);
  fs.copyFileSync("/Library/Documentation/License.lpdf/Contents/Resources/English.lproj/License.pdf", path.join(root, "license.pdf"));
}

async function main() {
  fixtures();

  // Protocol: both eras, version errors, discovery.
  const modern = new Client();
  const discover = await modern.request("server/discover");
  record("modern server/discover", discover.result?.resultType === "complete" && discover.result.supportedVersions.includes("2026-07-28"),
    discover.result?.supportedVersions?.join(", "));
  const wrongVersion = await modern.request("tools/list", { _meta: { ...META, "io.modelcontextprotocol/protocolVersion": "1999-01-01" } });
  const list = await modern.request("tools/list");
  record("modern tools/list", list.result?.tools?.length === 12, list.result?.tools?.map((t) => t.name).join(" "));

  const legacy = new Client({ modern: false });
  const init = await legacy.initialize("2025-06-18");
  const legacyList = await legacy.request("tools/list");
  record("legacy initialize + tools/list", init.result?.protocolVersion === "2025-06-18" && legacyList.result?.tools?.length === 12 && !legacyList.result.resultType);
  const capabilities = await legacy.call("nokren_capabilities", {});
  record("capabilities", capabilities.structuredContent?.roots?.[0] === root, JSON.stringify(capabilities.structuredContent?.dependencies));
  await legacy.close();

  // Clean a URL; invalid input.
  const cleaned = await modern.call("nokren_clean_link", { urls: ["https://example.com/a?utm_source=x&id=7&fbclid=1", "not a link"] });
  const [first, second] = cleaned.structuredContent.results;
  record("clean link", first.cleaned === "https://example.com/a?id=7" && second.status === "invalid", first.cleaned);

  // Convert an image, then again into the same folder: collision gets " 2".
  const image1 = await modern.waitForJob(await modern.call("nokren_convert_image", { path: "photo.png", format: "webp", max_size: 800, output_dir: "out" }));
  const image2 = await modern.waitForJob(await modern.call("nokren_convert_image", { path: "photo.png", format: "webp", max_size: 800, output_dir: "out" }));
  const dims = image1.outputs ? sh("sips", ["-g", "pixelWidth", "-g", "pixelHeight", image1.outputs[0]]).match(/\d+/g).slice(-2).join("x") : "";
  record("convert image", image1.state === "succeeded" && dims === "800x450", `${image1.outputs?.[0]} ${dims}`);
  record("output collision", image2.outputs?.[0] === path.join(root, "out/photo 2.webp") && fs.existsSync(image1.outputs[0]), image2.outputs?.[0]);

  // Audio and video.
  const audio = await modern.waitForJob(await modern.call("nokren_convert_media", { path: "clip.mp4", target: "audio", format: "mp3", output_dir: "out" }));
  const audioProbe = audio.outputs && probe(audio.outputs[0]);
  record("extract audio", audioProbe?.streams?.[0]?.codec_name === "mp3", audio.outputs?.[0] ?? audio.error);
  const video = await modern.waitForJob(await modern.call("nokren_convert_media", { path: "clip.mp4", target: "video", format: "mov", codec: "hevc", max_height: 240, output_dir: "out" }));
  const videoStream = video.outputs && probe(video.outputs[0]).streams.find((s) => s.codec_type === "video");
  record("convert video", videoStream?.codec_name === "hevc" && videoStream.height === 240, video.outputs?.[0] ?? video.error);

  // Transcription with a model that's already on this Mac.
  const models = capabilities.structuredContent.transcription_models.filter((m) => m.downloaded).map((m) => m.name);
  const model = ["small", "base"].find((m) => models.includes(m));
  if (model) {
    const transcript = await modern.waitForJob(await modern.call("nokren_transcribe", { path: "speech.aiff", model, language: "en", formats: ["txt"], output_dir: "out" }), 600);
    const text = transcript.outputs ? fs.readFileSync(transcript.outputs[0], "utf8") : "";
    record(`transcribe (${model})`, /9[.:]30/.test(text) && /room 4|room four/i.test(text) && transcript.text === text, text.trim() || transcript.error);
    const read = transcript.job_id && (await modern.call("nokren_read_output", { job_id: transcript.job_id, max_chars: 10 }));
    const header = read && JSON.parse(read.content[0].text);
    record("read output in pages", read && !read.isError && read.content[1].text === text.slice(0, 10) && header.next_offset === 10 && header.total_characters === [...text].length,
      read?.content?.[0]?.text);
  } else {
    record("transcribe", null, "no small or base model downloaded");
  }

  // PDF: package, sections, read one section.
  const doc = await modern.waitForJob(await modern.call("nokren_convert_document", { path: "license.pdf", preset: "agent", output_dir: "out" }));
  record("convert PDF (agent package)", doc.state === "succeeded" && fs.existsSync(path.join(doc.outputs[0], "index.json")), doc.outputs?.[0] ?? doc.error);
  const sections = (await modern.call("nokren_document_sections", { path: "license.pdf", wait_seconds: 30 })).structuredContent;
  // Like an agent: a heading match first, else read chunks in order until the topic shows up. (This
  // licence sets "7. Termination." in body type, so it isn't a detected heading.)
  const heading = sections.sections?.find((s) => /termination/i.test(s.title));
  let found = null;
  if (heading) {
    const read = await modern.call("nokren_document_read", { path: "license.pdf", section: heading.id });
    found = { id: heading.id, markdown: read.content[1].text };
  } else {
    for (const chunk of sections.chunks ?? []) {
      const read = await modern.call("nokren_document_read", { path: "license.pdf", chunk: chunk.id });
      if (/\bTermination\b/.test(read.content[1].text)) { found = { id: chunk.id, markdown: read.content[1].text }; break; }
    }
  }
  const page = found?.markdown.slice(0, found.markdown.indexOf("Termination")).match(/<!-- page (\d+) -->/g)?.pop();
  record("find and read a section", /<!-- page \d+ -->/.test(found?.markdown ?? "") && /terminate/i.test(found?.markdown ?? ""),
    found ? `${found.id}, Termination on ${page}` : "not found");

  // Errors: missing input, bad URL, path outside the root, unknown job.
  const missing = await modern.call("nokren_convert_image", { path: "nope.png" });
  record("nonexistent input", missing.isError && /doesn't exist/.test(missing.content[0].text), missing.content[0].text);
  const badURL = await modern.call("nokren_download_media", { url: "http://192.168.1.1/admin" });
  record("invalid URL", badURL.isError && /public http/.test(badURL.content[0].text), badURL.content[0].text);
  const outside = await modern.call("nokren_convert_image", { path: "/etc/hosts" });
  record("path outside root", outside.isError && /outside/.test(outside.content[0].text));

  // Concurrent jobs.
  const starts = await Promise.all(["a", "b", "c"].map((name) =>
    modern.call("nokren_convert_image", { path: "photo.png", format: "jpeg", output_dir: `concurrent-${name}`, wait_seconds: 0 })));
  const finished = await Promise.all(starts.map((s) => modern.waitForJob(s)));
  record("concurrent jobs", finished.every((s) => s.state === "succeeded" && fs.existsSync(s.outputs[0])), finished.map((s) => s.state).join(" "));

  // Start and cancel a long operation: ffmpeg stops, nothing partial stays.
  const long = await modern.call("nokren_convert_media", { path: "long.mp4", target: "video", format: "webm", output_dir: "cancel", wait_seconds: 0 });
  await sleep(2000);
  const runningChildren = childProcessesOf(modern.proc.pid).length;
  const cancelled = await modern.call("nokren_cancel_job", { job_id: long.structuredContent.job_id });
  await sleep(1500);
  record("start and cancel a long job", runningChildren > 0 && cancelled.structuredContent.state === "cancelled" && childProcessesOf(modern.proc.pid).length === 0
    && fs.readdirSync(path.join(root, "cancel")).length === 0, `children before ${runningChildren}, files after: ${fs.readdirSync(path.join(root, "cancel")).join(",") || "none"}`);
  const stdoutClean = modern.badLines.length === 0;
  await modern.close();

  // Interrupted client: stdin closes while a job runs; the server cancels it and exits.
  const interrupted = new Client();
  await interrupted.call("nokren_convert_media", { path: "long.mp4", target: "video", format: "webm", output_dir: "interrupted", wait_seconds: 0 });
  await sleep(2000);
  const before = childProcessesOf(interrupted.proc.pid).length;
  const started = Date.now();
  const exit = await interrupted.close();
  record("client closes stdin mid-job", before > 0 && exit.code === 0 && fs.readdirSync(path.join(root, "interrupted")).length === 0,
    `exit ${exit.code} after ${Date.now() - started} ms, leftovers: ${fs.readdirSync(path.join(root, "interrupted")).join(",") || "none"}`);

  // SIGTERM while a job runs, and an orphan check for its ffmpeg.
  const terminated = new Client();
  await terminated.call("nokren_convert_media", { path: "long.mp4", target: "video", format: "webm", output_dir: "terminated", wait_seconds: 0 });
  await sleep(2000);
  const ffmpegPids = childProcessesOf(terminated.proc.pid);
  terminated.proc.kill("SIGTERM");
  const termExit = await terminated.exited;
  await sleep(300);
  const orphans = ffmpegPids.filter((pid) => { try { process.kill(Number(pid), 0); return true; } catch { return false; } });
  record("SIGTERM mid-job", termExit.code === 0 && orphans.length === 0 && tempLeftovers(path.join(root, "terminated")).length === 0,
    `exit ${termExit.code}, orphans ${orphans.length}`);

  // The CLI itself, killed by an agent's timeout (SIGTERM).
  fs.mkdirSync(path.join(root, "cli"));
  const cli = spawn(binary, ["video", "--format", "webm", "--to", path.join(root, "cli"), path.join(root, "long.mp4")], { stdio: "ignore" });
  const cliExit = new Promise((resolve) => cli.on("exit", (code) => resolve(code)));
  await sleep(2000);
  const cliChildren = childProcessesOf(cli.pid);
  cli.kill("SIGTERM");
  const cliCode = await cliExit;
  await sleep(300);
  const cliOrphans = cliChildren.filter((pid) => { try { process.kill(Number(pid), 0); return true; } catch { return false; } });
  record("CLI SIGTERM mid-job", cliCode === 143 && cliOrphans.length === 0 && fs.readdirSync(path.join(root, "cli")).length === 0, `exit ${cliCode}`);

  if (network) {
    const net = new Client();
    const download = await net.waitForJob(await net.call("nokren_download_media",
      { url: "https://www.youtube.com/watch?v=jNQXAC9IVRw", audio_only: true, audio_format: "m4a", output_dir: "downloads" }), 300);
    const downloaded = download.outputs && probe(download.outputs[0]);
    record("download media (network)", downloaded?.streams?.[0]?.codec_type === "audio", download.outputs?.[0] ?? download.error);
    await net.close();
  } else {
    record("download media", null, "pass --network to run");
  }

  record("stdout carries only JSON-RPC", stdoutClean && wrongVersion.error?.code === -32022);
}

try {
  await main();
} catch (error) {
  record("run", false, error.stack);
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
const failed = results.filter((r) => r.ok === false);
console.log(`\n${results.filter((r) => r.ok).length} passed, ${failed.length} failed, ${results.filter((r) => r.ok === null).length} skipped`);
process.exit(failed.length ? 1 : 0);
