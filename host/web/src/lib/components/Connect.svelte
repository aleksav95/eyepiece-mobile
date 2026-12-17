<script lang="ts">
  // Start: connect the goggles. One button; the stages show while it works, and a second
  // click is asked for only when the browser needs a fresh permission for the ADB device.
  import { app, type ConnectStage } from "#web/app.svelte.ts";
  import { IN_APP } from "#web/native.ts";
  import Icon from "./Icon.svelte";
  import UsbClaimNote from "./UsbClaimNote.svelte";

  const ua = typeof navigator !== "undefined" ? navigator.userAgent : "";
  const mobile = /iPhone|iPad|iPod|Android/.test(ua);
  const tap = mobile ? "tap" : "click";
  const stages: [ConnectStage, string][] = IN_APP ? [
    ["usb", "Looking for the goggles on this Wi-Fi"],
    ["waiting", "Opening the connection"],
    ["reading", "Reading what's on the goggles"],
  ] : [
    ["usb", "Unlocking the goggles' USB access"],
    ["waiting", "Waiting for the goggles to reconnect"],
    ["reading", "Reading what's on the goggles"],
  ];
  const at = $derived(stages.findIndex(([k]) => k === app.stage));
  const connecting = $derived(app.screen === "connecting");
  // where the region writes 0,5 the iPhone's number keys offer a comma and no dot
  const address = { get: () => app.host, set: (v: string) => { app.host = v.replace(/[,٫]/g, "."); } };
  const watchOnly = $derived(IN_APP && !connecting ? app.watchOnly : null);
</script>

<div class="connect card">
  <div class="head">
    <span class="badge"><Icon name="goggles" size={30} /></span>
    <div class="stack tight">
      <span class="eyebrow">Get started</span>
      <h2>{app.needClick ? "One more click" : connecting ? "Connecting…" : watchOnly ? "Ready to watch" : "Connect your goggles"}</h2>
    </div>
  </div>

  {#if app.disconnected && !connecting && !app.needClick}
    <div class="note info" role="status">
      <Icon name="unlink" />
      <strong>Disconnected</strong>
      {#if IN_APP}
        <span>Nothing on the goggles changed: the mods, start at power-on and every setting are as they were.
          Connect again any time.</span>
      {:else}
        <span>This page let go of the USB connection, nothing else. Nothing on the goggles changed: the mods, start at
          power-on and every setting are as they were. Other programs (adb, ./tg, eyepiece-pc) can use the connection now.
          Connect again any time.</span>
      {/if}
    </div>
  {/if}

  {#if app.needClick}
    <p>The goggles restarted their USB connection in a new mode. {mobile ? "Tap" : "Click"} below and choose them in the list once more
      (they may show up under a different name).</p>
  {:else if connecting}
    <ol class="stages" aria-live="polite">
      {#each stages as [key, label], i (key)}
        <li class:done={i < at} class:now={i === at}>
          <span class="mark">{#if i < at}<Icon name="check" size={14} />{/if}</span>{label}
        </li>
      {/each}
    </ol>
  {:else if watchOnly}
    <div class="note info" role="status">
      <Icon name="monitor" />
      <strong>Only the picture works over Wi-Fi for now</strong>
      <span>The goggles at {watchOnly} don't accept changes from a phone. No tinkerglass version does yet, so nothing is
        wrong with yours. To change mods and settings, use tinkerglass.org/app on a computer.</span>
    </div>
  {:else if IN_APP}
    <ol class="how">
      <li>Switch the goggles on and wait for their menu.</li>
      <li>Open tinkerglass → Mods there and turn on Network, then Screen Cast.</li>
      <li>Join the same Wi-Fi with this phone: the goggles' hotspot, or your own network.</li>
    </ol>
  {:else}
    <ol class="how">
      <li>Switch the goggles on and wait for their menu.</li>
      <li>Plug them into this {mobile ? "phone" : "computer"} with a USB-C cable.</li>
      <li>{mobile ? "Tap" : "Click"} Connect and choose the goggles in the list.</li>
    </ol>
  {/if}

  <div class="row">
    {#if IN_APP && connecting}
      <button class="big" onclick={app.cancelConnect}>Cancel</button>
    {:else if watchOnly}
      <button class="primary big" onclick={() => app.watch(watchOnly)} disabled={!!app.busy}><Icon name="monitor" /> Watch</button>
      <button class="big" onclick={app.connect} disabled={!!app.busy}><Icon name="refresh" /> Look again</button>
    {:else if IN_APP}
      <button class="primary big" onclick={app.connect} disabled={!!app.busy}><Icon name="plug" /> Connect</button>
      <button class="big" onclick={() => app.watch()} disabled={!!app.busy}><Icon name="monitor" /> Watch only</button>
    {:else if app.needClick}
      <button class="primary big" onclick={app.pickDevice} disabled={!!app.busy}><Icon name="plug" /> Choose the goggles</button>
    {:else}
      <button class="primary big" onclick={app.connect} disabled={!!app.busy}>
        <Icon name="plug" /> {connecting ? "Connecting…" : "Connect"}
      </button>
    {/if}
  </div>

  {#if app.claimError !== null && !connecting}<UsbClaimNote />{/if}

  {#if !connecting}
    <div class="help">
      {#if IN_APP}
        <details>
          <summary>Put the goggles on your Wi-Fi</summary>
          <p class="small">Join the goggles' hotspot with this phone, then send them your network's name and password. A
            6-digit code on the goggles protects it.</p>
          <button onclick={app.wifiSetup} disabled={!!app.busy}><Icon name="globe" size={18} /> Set up Wi-Fi</button>
        </details>
        <details>
          <summary>Use an address</summary>
          <p class="small">For goggles that aren't found by themselves.</p>
          <form class="row addr" onsubmit={(e) => { e.preventDefault(); if (app.host.trim()) void app.connectWifi(app.host.trim()); }}>
            <input type="text" aria-label="Goggles address" bind:value={address.get, address.set} placeholder="192.168.4.1"
              inputmode="url" autocomplete="off" autocapitalize="off" spellcheck="false" />
            <button disabled={!!app.busy || !app.host.trim()}>Connect</button>
            <button type="button" onclick={() => app.watch(app.host.trim())} disabled={!!app.busy || !app.host.trim()}>Watch</button>
          </form>
        </details>
      {/if}
      {#if !IN_APP && !mobile && app.claimError === null}
        <details>
          <summary>Windows: the goggles don't show up in the list</summary>
          <p class="small">Install the WinUSB driver once: open <a href="https://zadig.akeo.ie">Zadig</a>, Options → List All Devices, choose
            <b>BULK Interface (Interface 4)</b> (USB ID 2CA3 0020 04), WinUSB, Install or Replace Driver. Only interface 4 is needed.
            Then replug the goggles and reload this page.</p>
          <p class="small">Still missing after Connect? Close other programs that use the goggles, e.g. a running <code>adb</code>
            (<code>adb kill-server</code>): on Windows only one program can use them at a time.</p>
        </details>
        <details>
          <summary>Linux: permission denied or goggles don't connect</summary>
          <p class="small">Run these two commands, then replug the goggles:</p>
          <pre class="cmd">echo 'SUBSYSTEM=="usb", ATTR&#123;idVendor&#125;=="2ca3", MODE="0660", TAG+="uaccess"' | sudo tee /etc/udev/rules.d/51-dji-goggles.rules
sudo udevadm control --reload</pre>
        </details>
      {/if}
      <details>
        <summary>What does connecting do?</summary>
        {#if IN_APP}<p class="small">It opens tinkerglass' own connection on the goggles and reads what is installed. Nothing on
          the goggles changes until you change a setting. The goggles need tinkerglass already: the first install needs a
          computer and a USB cable.</p>
        {:else}<p class="small">It turns on the goggles' developer access over USB (ADB), the way DJI's own tools do, and reads what is
          installed. Nothing on the goggles changes until you {tap} Install. A restart of the goggles turns the access off again.</p>{/if}
      </details>
    </div>
  {/if}

  {#if app.lines.length && (app.needClick || app.error)}
    <details><summary>Details</summary><pre class="log">{app.lines.join("\n")}</pre></details>
  {/if}
</div>

<style>
  .connect { max-width: 620px; margin-inline: auto; width: 100%; padding: 28px; gap: 18px; }
  .head { display: flex; gap: 16px; align-items: center; }
  .badge { display: inline-grid; place-items: center; width: 58px; height: 58px; border-radius: 16px; background: var(--accent-soft); color: var(--accent); flex: none; }
  .tight { gap: 4px; }
  .how { margin: 0; padding-left: 22px; display: grid; gap: 6px; color: var(--muted); }
  .how li::marker { color: var(--accent); font-weight: 700; }
  .stages { list-style: none; margin: 0; padding: 0; display: grid; gap: 10px; color: var(--muted); }
  .stages li { display: flex; gap: 12px; align-items: center; }
  .mark { width: 22px; height: 22px; border-radius: 50%; border: 2px solid var(--line-strong); display: inline-grid; place-items: center; flex: none; }
  .done { color: var(--ink); }
  .done .mark { background: var(--ok); border-color: var(--ok); color: var(--surface); }
  .now { color: var(--ink); font-weight: 620; }
  .now .mark { border-color: var(--accent); border-top-color: transparent; animation: spin 0.9s linear infinite; }
  @keyframes spin { to { transform: rotate(360deg); } }
  .help { display: grid; gap: 4px; border-top: 1px solid var(--line); padding-top: 12px; }
  .help p { padding: 6px 0 4px; }
  .addr { padding: 4px 0 8px; }
  .addr input { flex: 1 1 100%; min-width: 0; }
  .addr button { flex: 1; }
  .cmd { margin: 6px 0 2px; padding: 8px 10px; border: 1px solid var(--line); border-radius: 8px; background: var(--surface-2); font-size: 12px; line-height: 1.5; white-space: pre-wrap; overflow-wrap: anywhere; max-width: 100%; }
  @media (max-width: 600px) { .connect { padding: 20px; } .connect .big { width: 100%; } }
</style>
