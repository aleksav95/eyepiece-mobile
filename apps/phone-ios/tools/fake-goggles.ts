#!/usr/bin/env node
// A stand-in for goggles that serve the control link over Wi-Fi (v2 draft: no tinkerglass does yet),
// to work on the iPhone app without any. It holds an install planned from a bundle as ./tg install
// would, so the app reads real manifests, settings and panels; changes live in memory.
//
//   node apps/phone-ios/tools/fake-goggles.ts --bundle=out/tinkerglass-<v>.zip [--host=127.0.0.1] [--port=47805]
//        [--mods=a,b] [mod.zip ...]
//
// Like core.link: one client at a time, protocol 1. --host stays on this Mac unless you change it;
// nothing here asks who connects. For the picture run fake-bridge.mjs next to it.
import { readFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { readBundle } from "../../../host/core/src/bundle.ts";
import { device } from "../../../host/core/src/contract.ts";
import { composeLocalMods, readLocalModRelease } from "../../../host/core/src/mod/compose.ts";
import { makePlan } from "../../../host/core/src/plan.ts";
import { Capability, ClientMessage, Code, FrameReader, Protocol, ServerMessage, Topic, frame, type Response } from "../../../host/core/src/link.ts";

const arg = (k: string, d = "") => process.argv.find((a) => a.startsWith(`--${k}=`))?.slice(k.length + 3) ?? d;
const zips = process.argv.slice(2).filter((a) => !a.startsWith("--"));
const read = (f: string) => new Uint8Array(readFileSync(f));
if (!arg("bundle")) { console.error("usage: fake-goggles.ts --bundle=out/tinkerglass-<v>.zip [mod.zip ...]"); process.exit(2); }

const added = await Promise.all(zips.map((z) => readLocalModRelease(read(z))));
const bundle = await composeLocalMods(await readBundle(read(arg("bundle")), "official"), added);
const ids = [...arg("mods").split(",").filter(Boolean), ...added.map((m) => m.mod.meta.manifest.id)];
const plan = await makePlan(bundle, { mods: ids, bootStart: true }, "01.00.1600");

// ---- what is on them --------------------------------------------------------------------------
const root = `${device.paths.vendor_root}/${plan.dir}`;
const text = (s: string) => new TextEncoder().encode(s);
const files = new Map<string, Uint8Array>(plan.files.map((f) => [`${root}/${f.path}`, f.data]));
files.set(`${root}/${device.files.index}`, text(plan.index));
files.set("/proc/meminfo", text("MemTotal:         459856 kB\nMemAvailable:     201344 kB\n"));
const LOG = `${device.paths.log}/${device.files.log}`;
let logText = "";
const log = (who: string, s: string) => {
  logText += `${new Date().toISOString()} I ${who}[812] ${s}\n`;
  files.set(LOG, text(logText));
  console.log(`${who}: ${s}`);
};
const DF = `Filesystem              1K-blocks    Used Available Use% Mounted on
/dev/block/dm-0            607576  559772     47804  93% /system
/dev/block/mmcblk0p16      141024   56308     84716  40% /vendor
/dev/block/mmcblk0p22      499656   33724    465932   7% /data
/dev/block/vold/sdcard0  15564032 4121600  11442432  27% /mnt/media_rw/sdcard0
`;

const schema = new Map(plan.mods.map((m) => [m.manifest.id, m.manifest.config ?? {}]));
const stored = (v: unknown) => typeof v === "boolean" ? (v ? "1" : "0") : String(v ?? "");
const config = new Map([...schema].map(([id, c]) =>
  [id, Object.fromEntries(Object.entries(c).map(([k, s]) => [k, stored((s as { default?: unknown }).default)]))] as const));

let ui = 820, started = Date.now() - 95_000;
const status = () => JSON.stringify({
  ok: true, tgd: plan.version, installed: true, version: plan.version, dir: plan.dir,
  mods: plan.mods.map((m) => ({ id: m.manifest.id, version: m.manifest.version, kind: m.manifest.id.startsWith("core.") ? "core" : "mod" })),
  other_versions: [], boot_start_installed: true, boot_trigger: true, armed: true, disabled: false, attempts: 0, attempts_max: 2,
  build: { current: "10.00.67.17", installed: "10.00.67.17" }, last_boot: `${new Date(started).toISOString()} ok`, last_crash: null,
  session: { running: true, info: `mode=boot tgd=790 ui=${ui} started=${started} healthy=1`, health: `pid=${ui} loaded=4 expected=4 frames=5310 t=90` },
  stock_ui: "stopped", vendor_ro: true, ram: false, tree: null, usb: { enabled: true, active: false },
  battery: { soc: 82, charging: false, temp_c10: 312 },
});

// ---- the link ---------------------------------------------------------------------------------
let client: Socket | null = null;
let topics: Topic[] = [];
const send = (s: Socket, body: ServerMessage["body"]) => void s.write(frame(ServerMessage.encode({ body }).finish()));
const reload = () => setTimeout(() => {
  ui++; started = Date.now();
  log("tgd", `UI reloaded (pid ${ui})`);
  if (client && topics.includes(Topic.STATUS)) send(client, { $case: "event", value: { body: { $case: "status", value: {} } } });
}, 1500);

type Request = Extract<NonNullable<ClientMessage["body"]>, { $case: "request" }>["value"];
function answer(q: Request): Omit<Response, "id"> {
  const ok = (body?: Response["body"]) => ({ code: Code.OK, message: "", body });
  const no = (code: Code, message: string) => ({ code, message, body: undefined });
  const b = q.body;
  switch (b?.$case) {
    case "status":
      return ok({ $case: "status", value: { version: plan.version, session: "boot", healthy: true, apps: [], tgd: status() } });
    case "getConfig": {
      const of = b.value.mod ? [b.value.mod] : [...config.keys()];
      if (of.some((m) => !config.has(m))) return no(Code.NOT_FOUND, `${b.value.mod} has no settings`);
      return ok({ $case: "config", value: { mods: of.map((mod) => ({ mod, values: Object.entries(config.get(mod)!).map(([key, value]) => ({ key, value })) })) } });
    }
    case "setConfig": {
      const { mod, values, apply } = b.value, c = config.get(mod), s = schema.get(mod) as Record<string, { live?: boolean }>;
      if (!c || values.some((v) => !(v.key in c))) return no(Code.NOT_FOUND, `${mod} has no such setting`);
      const changed = values.filter((v) => c[v.key] !== v.value);
      for (const v of changed) c[v.key] = v.value;
      log(mod, `settings changed: ${changed.map((v) => v.key).join(", ") || "none"}`);
      const reloadNeeded = changed.some((v) => !s[v.key].live);
      if (reloadNeeded && apply) reload();
      return ok({ $case: "configSet", value: { values, reloadNeeded, reloading: reloadNeeded && apply } });
    }
    case "readFile": {
      const f = files.get(b.value.path);
      if (!f) return ok({ $case: "file", value: { exists: false, size: 0, offset: 0, data: new Uint8Array() } });
      const at = b.value.offset < 0 ? Math.max(0, f.length + b.value.offset) : b.value.offset;
      return ok({ $case: "file", value: { exists: true, size: f.length, offset: at, data: f.slice(at, at + Math.min(b.value.length || 12288, 12288)) } });
    }
    case "writeFile": {
      const { path, offset, data, last, remove } = b.value;
      if (/^\/(system|vendor)\//.test(path)) return no(Code.DENIED, `${path}: not over this link`);
      if (remove) files.delete(path);
      else {
        const part = files.get(`${path}.part`)?.slice(0, offset) ?? new Uint8Array();
        const whole = new Uint8Array(part.length + data.length);
        whole.set(part); whole.set(data, part.length);
        files.set(last ? path : `${path}.part`, whole);
        if (last) { files.delete(`${path}.part`); log("link", `wrote ${path} (${whole.length} bytes)`); }
      }
      return ok({ $case: "written", value: { size: offset + data.length } as never });
    }
    case "diskUsage": return ok({ $case: "diskUsage", value: { df: DF } });
    case "reload": reload(); return ok();
    default: return no(Code.UNKNOWN_REQUEST, `the stand-in does not do ${b?.$case ?? "this"}`);
  }
}

log("tgd", `session started (boot), ${plan.mods.length} mods`);
const port = Number(arg("port", "47805")), host = arg("host", "127.0.0.1");
createServer((s) => {
  if (client) { s.destroy(); return; }
  client = s;
  topics = [];
  const frames = new FrameReader();
  s.on("error", () => {});
  s.on("close", () => { if (client === s) client = null; console.log("the app left"); });
  s.on("data", (d: Buffer) => {
    for (const f of frames.push(d)) {
      const m = ClientMessage.decode(f).body;
      if (m?.$case === "hello") {
        log("link", `hello from ${m.value.client}`);
        send(s, { $case: "welcome", value: { protocol: Protocol.V1, version: plan.version, interface: 0, capabilities: [
          Capability.STATUS, Capability.CONFIG, Capability.FILES, Capability.EVENTS, Capability.RELOAD] } });
      } else if (m?.$case === "subscribe") topics = m.value.topics;
      else if (m?.$case === "request") send(s, { $case: "response", value: { id: m.value.id, ...answer(m.value) } });
    }
  });
}).listen(port, host, () => console.log(`stand-in goggles on ${host}:${port}: ${plan.mods.map((m) => m.manifest.id).join(", ")}`));
