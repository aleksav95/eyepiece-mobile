// The iPhone app (apps/phone-ios) shows this same site in a web view and adds what iOS gives no
// web page: a connection to the goggles over Wi-Fi, the Screen Cast picture, and Wi-Fi setup.
// Everything else is this site, unchanged. The bytes are the control protocol of link.ts.
import type { Pipe } from "#core/link.ts";

type Answer = Record<string, unknown> | null;
interface Handler { postMessage(message: Record<string, unknown>): Promise<Answer> }

const handler = (): Handler | undefined =>
  typeof window === "undefined" ? undefined
    : (window as { webkit?: { messageHandlers?: Record<string, Handler> } }).webkit?.messageHandlers?.tinkerglass;

/** Runs inside the iPhone app. */
export const IN_APP = !!handler();

const call = async (op: string, args: Record<string, unknown> = {}): Promise<Record<string, unknown>> => {
  const h = handler();
  if (!h) throw new Error("not in the tinkerglass app");
  return (await h.postMessage({ op, ...args })) ?? {};
};

const toBase64 = (b: Uint8Array): string => {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
};
const fromBase64 = (s: string): Uint8Array => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

/** The address the app used last (the hotspot's at first). */
export const lastHost = async (): Promise<string> => String((await call("host")).host ?? "");

/** Looks for goggles on this Wi-Fi, and at `host` if given; their address. */
export const findGoggles = async (host?: string): Promise<string> => String((await call("find", host ? { host } : {})).host ?? "");

/** The control connection to the goggles at `host`, as a byte pipe for ControlLink. */
export async function openWifi(host: string): Promise<Pipe> {
  const { id } = await call("open", { host });
  return {
    send: async (data) => { await call("send", { id, data: toBase64(data) }); },
    recv: async () => fromBase64(String((await call("recv", { id })).data ?? "")),
    close: async () => { await call("close", { id }).catch(() => {}); },
  };
}

/** Ends a search and every open connection; what waits for them fails. */
export const cancelConnect = async (): Promise<void> => { await call("cancel"); };

/** Screen Cast's picture in the app's own player; resolves when it was closed. */
export const watch = async (host: string): Promise<void> => { await call("watch", { host }); };

/** The sheet that puts the goggles on a Wi-Fi network; their new address, or "" . */
export const wifiSetup = async (): Promise<string> => String((await call("wifiSetup")).host ?? "");
