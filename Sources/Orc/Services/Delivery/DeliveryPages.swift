import Foundation

/// Static pages and the `window.orc` shim served to browsers by the delivery server.
enum DeliveryPages {
    private static let style = """
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="color-scheme" content="light dark">
    <style>
      :root { --bg:#f5f5f7; --card:#fff; --text:#1d1d1f; --muted:#6e6e73; --accent:#5b5bd6; --line:rgba(0,0,0,.08); }
      @media (prefers-color-scheme: dark) { :root { --bg:#111113; --card:#1c1c1f; --text:#f5f5f7; --muted:#9a9aa0; --line:rgba(255,255,255,.08); } }
      * { box-sizing: border-box; }
      body { margin:0; font:16px -apple-system, system-ui, sans-serif; background:var(--bg); color:var(--text);
             padding: max(20px, env(safe-area-inset-top)) 16px 32px; }
      h1 { font-size:24px; margin:8px 0 4px; } p { color:var(--muted); margin:0 0 20px; }
      .card { background:var(--card); border:1px solid var(--line); border-radius:14px; padding:16px; }
      a.app { display:flex; gap:12px; align-items:center; padding:14px 16px; margin-bottom:10px; text-decoration:none; color:inherit; }
      .glyph { width:40px; height:40px; border-radius:11px; background:color-mix(in srgb, var(--accent) 15%, transparent);
               color:var(--accent); display:grid; place-items:center; font-weight:600; flex:none; }
      .name { font-weight:600; } .details { color:var(--muted); font-size:14px; }
      .warn { color:#c2410c; font-size:13px; }
      input { width:100%; font:28px ui-monospace, monospace; letter-spacing:8px; text-align:center; padding:12px;
              border-radius:12px; border:1px solid var(--line); background:var(--bg); color:var(--text); }
      button { width:100%; margin-top:12px; padding:14px; border:0; border-radius:12px; background:var(--accent);
               color:#fff; font:600 16px -apple-system, system-ui, sans-serif; }
      .error { color:#dc2626; margin-top:12px; min-height:20px; }
    </style>
    """

    static let pair = """
    <!doctype html><html><head><meta charset="utf-8"><title>Pair with Orc</title>\(style)</head><body>
    <h1>Pair with Orc</h1>
    <p>On your Mac open Orc → Devices → Pair a device, then scan the QR code or type the 6-digit code.</p>
    <form class="card" id="form">
      <input id="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" placeholder="000000">
      <button type="submit">Pair</button>
      <div class="error" id="error"></div>
    </form>
    <script>
      const form = document.getElementById('form'), input = document.getElementById('code'), error = document.getElementById('error');
      const deviceName = () => {
        const ua = navigator.userAgent;
        if (/iPhone/.test(ua)) return 'iPhone (browser)';
        if (/iPad/.test(ua)) return 'iPad (browser)';
        if (/Android/.test(ua)) return 'Android (browser)';
        if (/SmartTV|Tizen|Web0S|BRAVIA|AFT/.test(ua)) return 'TV (browser)';
        return 'Browser';
      };
      async function pair(code) {
        error.textContent = '';
        const r = await fetch('/v1/pair', { method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ code, deviceName: deviceName(), platform: 'web' }) });
        if (r.ok) { location.replace('/'); return; }
        const body = await r.json().catch(() => ({}));
        error.textContent = body.error?.message || 'Pairing failed';
      }
      form.addEventListener('submit', e => { e.preventDefault(); pair(input.value.trim()); });
      const code = new URLSearchParams(location.search).get('code');
      if (code) { input.value = code; history.replaceState(null, '', '/pair'); pair(code); }
    </script>
    </body></html>
    """

    static func home(macName: String) -> String {
        let escaped = macName.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Orc</title>\(style)
        <script src="/orc-bridge.js"></script></head><body>
        <h1>Orc</h1>
        <p>Apps from \(escaped). They reload here when you change them on the Mac.</p>
        <div id="apps"></div>
        <script>
          const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
          window.orcRenderApps = apps => {
            document.getElementById('apps').innerHTML = apps.length ? apps.map(a => `
              <a class="app card" href="/apps/${a.id}/">
                <div class="glyph">${esc(a.name).slice(0, 1)}</div>
                <div><div class="name">${esc(a.name)}</div><div class="details">${esc(a.details)}</div>
                ${a.unavailable.length ? `<div class="warn">Not on this device: ${a.unavailable.map(esc).join(', ')}</div>` : ''}</div>
              </a>`).join('') : '<div class="card details">No apps are enabled for devices yet. In Orc → Devices, turn on "Phones and browsers" for an app.</div>';
          };
          fetch('/v1/apps').then(r => r.json()).then(b => window.orcRenderApps(b.apps || []));
        </script>
        </body></html>
        """
    }

    /// `window.orc` for browsers: same method names as the Mac webview. Device-side methods run
    /// here, Mac-only ones are relayed over the socket, the rest reject with unavailable_on_target.
    static let bridge = #"""
    (() => {
      const APP = __APP__;
      const PERMISSIONS = __PERMISSIONS__;
      const UNAVAILABLE = new Set(['performActiveAppAction', 'runTerminalCommand', 'startTerminalSession',
        'listTerminalSessions', 'readTerminalSession', 'sendTerminalInput', 'stopTerminalSession']);
      const pending = new Map();
      let nextId = 1, ws = null, queue = [], backoff = 500;

      const send = message => {
        const text = JSON.stringify(message);
        if (ws && ws.readyState === 1) ws.send(text);
        else if (queue.length < 200) queue.push(text);
      };
      const fail = (code, message) => Object.assign(new Error(message), { code });

      function connect() {
        ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/v1/socket');
        ws.onopen = () => {
          backoff = 500;
          ws.send(JSON.stringify({ type: 'hello', platform: 'web', protocol: 1 }));
          ws.send(JSON.stringify({ type: 'opened', appId: APP }));
          queue.splice(0).forEach(text => ws.send(text));
        };
        ws.onmessage = event => {
          let m; try { m = JSON.parse(event.data); } catch { return; }
          if (m.type === 'bridge.result') {
            const p = pending.get(m.id); if (!p) return;
            pending.delete(m.id);
            m.ok ? p.resolve(m.result) : p.reject(fail(m.error?.code || 'failed', m.error?.message || 'Failed'));
          } else if (m.type === 'reload' && m.appId === APP) {
            location.reload();
          } else if (m.type === 'open' && m.appId !== APP) {
            location.href = '/apps/' + m.appId + '/';
          } else if (m.type === 'apps.changed' && !APP && window.orcRenderApps) {
            window.orcRenderApps(m.apps || []);
          } else if (m.type === 'revoked' || (m.type === 'error' && m.code === 'unauthorized')) {
            location.href = '/pair';
          }
        };
        ws.onclose = () => {
          for (const p of pending.values()) p.reject(fail('mac_offline', 'Orc on the Mac is not reachable'));
          pending.clear();
          setTimeout(connect, backoff);
          backoff = Math.min(backoff * 2, 10000);
        };
      }
      connect();

      if (APP) {
        for (const level of ['log', 'info', 'warn', 'error']) {
          const original = console[level].bind(console);
          console[level] = (...args) => {
            original(...args);
            try {
              send({ type: 'log', appId: APP, level, ts: Date.now(), args: args.map(a => {
                if (typeof a === 'string') return a;
                if (a instanceof Error) return a.stack || a.message;
                try { return JSON.stringify(a); } catch { return String(a); }
              }) });
            } catch {}
          };
        }
        window.addEventListener('error', e => console.error(e.message + ' @ ' + e.filename + ':' + e.lineno));
        window.addEventListener('unhandledrejection', e => console.error('Unhandled rejection: ' + (e.reason?.stack || e.reason)));
      }

      const relay = (method, params) => new Promise((resolve, reject) => {
        const id = nextId++;
        pending.set(id, { resolve, reject });
        send({ type: 'bridge.call', id, appId: APP, method, params });
      });
      const copyText = async text => {
        try { await navigator.clipboard.writeText(text); }
        catch {
          const area = document.createElement('textarea');
          area.value = text; document.body.appendChild(area); area.select();
          document.execCommand('copy'); area.remove();
        }
        return { ok: true };
      };
      const local = {
        copyToClipboard: p => copyText(String(p?.text ?? '')),
        openURL: p => { window.open(p.url, '_blank', 'noopener'); return { ok: true }; },
        getClipboardHistory: () => ({ items: [], changeCount: 0 }),
        removeClipboardItem: () => ({ ok: true }),
      };
      const invoke = (method, params = {}) => {
        if (local[method]) return Promise.resolve().then(() => local[method](params));
        if (UNAVAILABLE.has(method)) return Promise.reject(fail('unavailable_on_target', method + ' is not available on this device'));
        if (!APP) return Promise.reject(fail('permission_denied', 'No app is open'));
        return relay(method, params);
      };

      const orc = {
        environment: { kind: 'runtimeWeb', version: 1, target: 'web', permissions: PERMISSIONS },
        invoke,
        subscribe(method, callback, onError = console.error, interval = 3000) {
          let stopped = false, busy = false;
          const tick = async () => {
            if (stopped || busy) return;
            busy = true;
            try { const value = await invoke(method); if (!stopped) callback(value); }
            catch (error) { if (!stopped) onError(error); }
            finally { busy = false; }
          };
          const timer = setInterval(tick, Math.max(1000, interval));
          const stop = () => { stopped = true; clearInterval(timer); };
          window.addEventListener('pagehide', stop, { once: true });
          tick();
          return stop;
        },
        onClipboardChanged(callback, onError) { return this.subscribe('getClipboardHistory', callback, onError, 1000); },
        onActiveAppsChanged(callback, onError) { return this.subscribe('getActiveApps', callback, onError); },
        backend: {
          async fetch(path, init = {}) {
            const raw = init.body;
            const body = typeof raw === 'string' ? raw : (raw == null ? undefined : JSON.stringify(raw));
            const headers = Object.assign({}, init.headers || {});
            if (body !== undefined && typeof raw !== 'string' && !Object.keys(headers).some(k => k.toLowerCase() === 'content-type')) {
              headers['Content-Type'] = 'application/json';
            }
            const r = await fetch('/apps/' + APP + '/backend' + path, { method: init.method || 'GET', headers, body });
            const text = await r.text();
            const h = {}; r.headers.forEach((v, k) => { h[k] = v; });
            return { status: r.status, ok: r.ok, headers: h, text: async () => text, json: async () => JSON.parse(text) };
          },
          status: () => invoke('getBackendStatus'),
          logs: () => invoke('getBackendLogs'),
          restart: () => invoke('restartBackend'),
        },
      };
      for (const name of ['getCapabilities', 'getStorageUsage', 'scanStorageFolders', 'getCPUUsage', 'getLargeContainerUsage',
        'getContainerDiskUsage', 'getContainerUsage', 'performContainerAction', 'getMemoryUsage', 'getActiveApps', 'getAppIcon',
        'getClipboardHistory', 'removeClipboardItem', 'performActiveAppAction', 'getAppState', 'setAppState', 'createTask',
        'listTasks', 'getTask', 'appendTask', 'copyToClipboard', 'openURL', 'runTerminalCommand', 'startTerminalSession',
        'listTerminalSessions', 'readTerminalSession', 'sendTerminalInput', 'stopTerminalSession', 'reloadApps']) {
        orc[name] = (params = {}) => invoke(name, params);
      }
      window.orc = orc;
    })();
    """#
}
