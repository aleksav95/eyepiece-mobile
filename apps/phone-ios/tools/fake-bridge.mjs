#!/usr/bin/env node
// A stand-in for Screen Cast's network bridge (mods/screencast/bridge, wire format in bridge.h),
// for testing the iPhone app and tgcast-check without goggles. It plays a recorded Annex-B H.264
// file (e.g. from `tg screencast --out=lv.h264`) in a loop as the liveview.
//
//   node tools/fake-bridge.mjs --file=lv.h264 [--host=127.0.0.1] [--port=47800] [--discovery-port=47801]
//        [--fps=30] [--size=1920x1080] [--garbage=100] [--drop-after=S] [--stop-after=S]
//
// Like the bridge: one viewer at a time (a second gets DONE "another PC is already casting"), the
// first frame is an IDR frame, PING gets PONG, STAT once a second, QUIT ends the session, and UDP
// `TGD?` gets `TGD! <ip> <port>\n`. --garbage sends stale bytes and a stale INFO first (the reader
// must skip them); --drop-after closes the socket without DONE (a lost link); --stop-after sends
// DONE "the bridge was stopped".
import { createServer } from "node:net";
import { createSocket } from "node:dgram";
import { readFileSync } from "node:fs";

const arg = (k, d) => { const a = process.argv.find((x) => x.startsWith(`--${k}=`)); return a ? a.slice(k.length + 3) : d; };
const file = arg("file");
if (!file) { console.error("usage: fake-bridge.mjs --file=stream.h264 [options]"); process.exit(2); }
const host = arg("host", "127.0.0.1"), port = Number(arg("port", "47800")), discoveryPort = Number(arg("discovery-port", "47801"));
const fps = Number(arg("fps", "30"));
const [width, height] = arg("size", "1920x1080").split("x").map(Number);
const garbage = Number(arg("garbage", "0"));
const dropAfter = Number(arg("drop-after", "0")), stopAfter = Number(arg("stop-after", "0"));
const VERSION = 5, H264 = 1;

// ---- the recording, split into access units (a new one at an AUD, an SPS or a first slice after a slice)
function nals(buf) {
  const out = []; let start = -1;
  for (let i = 0; i + 2 < buf.length; i++) {
    if (buf[i] === 0 && buf[i + 1] === 0 && buf[i + 2] === 1) {
      if (start >= 0) { let e = i; while (e > start && buf[e - 1] === 0) e--; out.push(buf.subarray(start, e)); }
      start = i + 3; i += 2;
    }
  }
  if (start >= 0) out.push(buf.subarray(start));
  return out;
}
const units = [];
{
  let cur = [], slice = false;
  for (const n of nals(readFileSync(file))) {
    const t = n[0] & 0x1f, first = (t === 1 || t === 5) && n.length > 1 && (n[1] & 0x80) !== 0;
    if (cur.length && (t === 9 || (slice && (t === 7 || first)))) { units.push(cur); cur = []; slice = false; }
    cur.push(Buffer.from([0, 0, 0, 1]), n);
    if (t === 1 || t === 5) slice = true;
  }
  if (cur.length) units.push(cur);
}
const aus = units.map((parts) => {
  const data = Buffer.concat(parts);
  return { data, key: parts.some((p) => p.length > 4 && (p[0] & 0x1f) === 5) };
});
const firstKey = aus.findIndex((a) => a.key);
if (firstKey < 0) { console.error("no IDR frame in the file"); process.exit(2); }
console.log(`fake bridge: ${aus.length} access units from ${file}, ${aus.filter((a) => a.key).length} key frames, ${fps} fps`);

// ---- records
const t0 = process.hrtime.bigint();
const nowUs = () => (process.hrtime.bigint() - t0) / 1000n + 1_000_000_000n; // the "device" clock: offset from the phone's
function record(tag, ...parts) {
  const body = Buffer.concat(parts);
  const head = Buffer.alloc(8);
  head.writeUInt32BE(4 + body.length, 0); head.write(tag, 4, "latin1");
  return Buffer.concat([head, body]);
}
const u32 = (...v) => { const b = Buffer.alloc(4 * v.length); v.forEach((x, i) => b.writeUInt32BE(x >>> 0, 4 * i)); return b; };
const u64 = (v) => { const b = Buffer.alloc(8); b.writeBigUInt64BE(BigInt(v)); return b; };
const info = (nonce) => record("INFO", u32(VERSION, nonce, width, height, fps, H264));

let viewer = null;
const server = createServer((sock) => {
  sock.setNoDelay(true);
  const who = `${sock.remoteAddress}:${sock.remotePort}`;
  let buf = Buffer.alloc(0), session = null;
  const end = (why) => {
    if (why !== null) { try { sock.write(record("DONE", Buffer.from(why))); } catch {} }
    if (session) { clearInterval(session.frames); clearInterval(session.stats); clearTimeout(session.timer); session = null; }
    if (viewer === sock) viewer = null;
    sock.end();
  };
  sock.on("data", (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (buf.length >= 8) {
      const n = buf.readUInt32BE(0);
      if (n < 4 || n > 16 << 20) return end(`bogus record length ${n}`);
      if (buf.length < 4 + n) break;
      const tag = buf.toString("latin1", 4, 8), body = buf.subarray(8, 4 + n);
      buf = buf.subarray(4 + n);
      if (tag === "HELO" && body.length >= 20) {
        const [version, nonce, pixfmt, scale, rate] = [0, 4, 8, 12, 16].map((o) => body.readUInt32BE(o));
        if (version !== VERSION) return end(`the PC speaks protocol ${version}, this bridge ${VERSION}: update the mods or the PC side`);
        if (pixfmt !== 0 && pixfmt !== H264) return end("NV12 over the network needs --scale=4");
        if (scale || rate) return end("the liveview stream has the size and rate the goggles encode it at: scale and fps must be 0");
        if (viewer && viewer !== sock) return end("another PC is already casting: one at a time");
        viewer = sock;
        console.log(`${who}: HELO nonce ${nonce}`);
        if (garbage) sock.write(Buffer.concat([Buffer.alloc(garbage, 0xab), info(nonce ^ 1), record("FRAM", u64(1), u32(0), Buffer.from([1, 2, 3]))]));
        let i = firstKey, seq = 0, sent = 0, bytes = 0, keys = 0, lag = 0, minF = 0, maxF = 0;
        // the real bridge sends INFO, then the first FRAM; do the same
        const first = () => {
          sock.write(info(nonce));
          const au = aus[i]; i = (i + 1) % aus.length;
          sock.write(record("FRAM", u64(nowUs()), u32(seq++), au.data));
          sent++; bytes += au.data.length; keys += au.key ? 1 : 0;
        };
        first();
        session = {
          frames: setInterval(() => { const au = aus[i]; i = (i + 1) % aus.length; const pts = nowUs();
            sock.write(record("FRAM", u64(pts), u32(seq++), au.data)); sent++; bytes += au.data.length; if (au.key) keys++;
            minF = minF ? Math.min(minF, au.data.length) : au.data.length; maxF = Math.max(maxF, au.data.length); lag += Number(nowUs() - pts); }, 1000 / fps),
          stats: setInterval(() => {
            sock.write(record("STAT", u64(nowUs()), u32(1000, sent, sent, 0, 0, bytes, minF, maxF, keys, sent ? Math.round(lag / sent) : 0, 0)));
            sent = bytes = keys = lag = minF = maxF = 0;
          }, 1000),
          timer: dropAfter ? setTimeout(() => { console.log(`${who}: dropping the link`); clearInterval(session.frames); clearInterval(session.stats); sock.destroy(); if (viewer === sock) viewer = null; }, dropAfter * 1000)
               : stopAfter ? setTimeout(() => end("the bridge was stopped"), stopAfter * 1000) : null,
        };
      } else if (tag === "PING" && body.length >= 8 && session) { // the bridge skips everything before a HELO
        sock.write(record("PONG", body.subarray(0, 8), u64(nowUs())));
      } else if (tag === "QUIT") {
        console.log(`${who}: QUIT`);
        return end(null);
      }
    }
  });
  sock.on("error", () => {});
  sock.on("close", () => { if (session) { clearInterval(session.frames); clearInterval(session.stats); clearTimeout(session.timer); } if (viewer === sock) viewer = null; });
});
server.listen(port, host, () => console.log(`fake bridge: TCP ${host}:${port}`));

const udp = createSocket("udp4");
udp.on("message", (msg, r) => {
  if (msg.toString("latin1") === "TGD?") udp.send(Buffer.from(`TGD! ${host} ${port}\n`), r.port, r.address);
});
udp.bind(discoveryPort, host, () => console.log(`fake bridge: discovery UDP ${host}:${discoveryPort}`));
