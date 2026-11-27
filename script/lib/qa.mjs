// QA pass: static checks of every mini app, Swift tests, browser extension tests, docs consistency.
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import {spawnSync} from "node:child_process";
import {fileURLToPath} from "node:url";
import {appendLog, root, qaDir} from "./qa-log.mjs";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const started = Date.now();
const checks = [];
const add = (id, title, status, items = [], note = "") => checks.push({id, title, status, note, items});
const exists = (p) => { try { return fs.statSync(p).isFile(); } catch { return false; } };
const readJSON = (p) => JSON.parse(fs.readFileSync(p, "utf8"));
const rel = (p) => p.startsWith(repo + "/") ? p.slice(repo.length + 1) : p.replace(process.env.HOME || "", "~");

// App folders: the user's apps and the core apps shipped from MiniApps/.
const appDirs = [];
for (const base of [path.join(root, "Apps"), path.join(repo, "MiniApps")]) {
  if (!fs.existsSync(base)) continue;
  for (const name of fs.readdirSync(base).sort()) {
    const dir = path.join(base, name);
    if (fs.statSync(dir).isDirectory() && exists(path.join(dir, "manifest.json"))) appDirs.push(dir);
  }
}

function walk(dir, out = []) {
  for (const e of fs.readdirSync(dir, {withFileTypes: true})) {
    if (e.name.startsWith(".") || e.name === "node_modules" || e.name === "vendor") continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out);
    else if (/\.(m?js)$/.test(e.name)) out.push(p);
  }
  return out;
}

// (a) JS syntax: node --check on every file, plus inline <script> blocks of html files.
{
  const bad = []; let n = 0;
  for (const dir of appDirs) {
    for (const f of walk(dir)) {
      n++;
      const r = spawnSync("node", ["--check", f], {encoding: "utf8"});
      if (r.status !== 0) bad.push(`${rel(f)}: ${(r.stderr || "").split("\n").find((l) => /Error/.test(l)) || "syntax error"}`);
    }
    for (const e of fs.readdirSync(dir).filter((x) => x.endsWith(".html"))) {
      const html = fs.readFileSync(path.join(dir, e), "utf8");
      for (const m of html.matchAll(/<script(?![^>]*\bsrc=)([^>]*)>([\s\S]*?)<\/script>/gi)) {
        if (/type\s*=\s*["']?(module|application\/json|importmap)/i.test(m[1])) continue;
        n++;
        try { new vm.Script(m[2], {filename: `${rel(path.join(dir, e))}<script>`}); } catch (err) { bad.push(`${rel(path.join(dir, e))} inline script: ${err.message}`); }
      }
    }
  }
  add("js-syntax", `JavaScript syntax (${n} files and inline scripts, vendor/ skipped)`, bad.length ? "fail" : "pass", bad);
}

// (b) manifests
const knownPermissions = (() => {
  try {
    const src = fs.readFileSync(path.join(repo, "Sources/Orc/Models/AppModels.swift"), "utf8");
    const body = src.match(/enum RuntimeWebAppPermission[^{]*\{([\s\S]*?)\n\}/)[1];
    return [...body.matchAll(/^\s*case\s+(\w+)/gm)].map((m) => m[1]);
  } catch { return null; }
})();
const manifests = {};
{
  const bad = [];
  for (const dir of appDirs) {
    const name = `${rel(dir)}`;
    let m;
    try { m = readJSON(path.join(dir, "manifest.json")); } catch (e) { bad.push(`${name}: manifest.json is not valid JSON (${e.message})`); continue; }
    manifests[dir] = m;
    if (m.schemaVersion !== 1) bad.push(`${name}: schemaVersion must be 1`);
    for (const k of ["id", "name", "kind", "entry"]) if (!m[k] || typeof m[k] !== "string") bad.push(`${name}: missing "${k}"`);
    if (m.entry && !exists(path.join(dir, m.entry))) bad.push(`${name}: entry "${m.entry}" does not exist`);
    if (!exists(path.join(dir, "icon.svg")) && !exists(path.join(dir, "icon.png"))) bad.push(`${name}: no icon.svg or icon.png`);
    if (m.backend?.entry && !exists(path.join(dir, m.backend.entry))) bad.push(`${name}: backend entry "${m.backend.entry}" does not exist`);
    for (const s of m.surfaces || []) if (s.entry && !exists(path.join(dir, s.entry))) bad.push(`${name}: surface entry "${s.entry}" does not exist`);
    if (knownPermissions) for (const p of m.permissions || []) if (!knownPermissions.includes(p)) bad.push(`${name}: unknown permission "${p}"`);
    if ((m.permissions || []).includes("mediaManage") && m.id !== "media-library") bad.push(`${name}: only the Library app may use mediaManage`);
    const ids = new Set();
    for (const t of m.tests || []) {
      if (!t.id || ids.has(t.id)) bad.push(`${name}: test id "${t.id}" missing or duplicated`);
      ids.add(t.id);
    }
  }
  add("manifests", `Manifests (${appDirs.length} apps)`, bad.length ? "fail" : "pass", bad,
    knownPermissions ? "" : "permission list not read from AppModels.swift, permissions not checked");
}

// (c) dom tests: no browser or jsdom here, so only static checks. The real run happens inside Orc.
{
  const bad = [], warn = []; let n = 0;
  const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
  for (const [dir, m] of Object.entries(manifests)) {
    const pages = fs.readdirSync(dir).filter((x) => x.endsWith(".html")).map((x) => fs.readFileSync(path.join(dir, x), "utf8"));
    const haystack = pages.join("\n") + "\n" + walk(dir).map((f) => fs.readFileSync(f, "utf8")).join("\n");
    for (const t of m.tests || []) {
      for (const field of ["script", "setup"]) {
        if (!t[field]) continue;
        n++;
        try { new AsyncFunction("assert", "wait", "$", "$$", "style", "color", "contrast", t[field]); }
        catch (e) { bad.push(`${rel(dir)} test ${t.id}.${field}: ${e.message}`); }
      }
      for (const sel of (t.script || "").matchAll(/\$\$?\(\s*['"]#([\w-]+)['"]/g)) {
        if (!haystack.includes(sel[1])) { const w = `${rel(dir)} test ${t.id}: #${sel[1]} appears nowhere in the app's HTML or JS`; if (!warn.includes(w)) warn.push(w); }
      }
    }
  }
  add("dom-tests-static", `Manifest dom tests, static (${n} scripts parse; selector ids exist)`, bad.length ? "fail" : warn.length ? "warn" : "pass", [...bad, ...warn],
    "Not executed: running them needs a real page (no jsdom without dependencies). Orc runs them after each chat change.");
}

// (d) Swift tests and browser extension tests
function run(id, title, cmd, args, opts = {}) {
  const t = Date.now();
  const r = spawnSync(cmd, args, {cwd: repo, encoding: "utf8", maxBuffer: 64 << 20, timeout: opts.timeout || 600000});
  const out = (r.stdout || "") + (r.stderr || "");
  const lines = out.split("\n");
  const failing = lines.filter((l) => /error:|✘|failed|not ok|Issue recorded/i.test(l)).slice(0, 40);
  const status = r.status === 0 ? "pass" : "fail";
  const items = status === "fail" ? (failing.length ? failing : lines.slice(-15)).map((l) => l.slice(0, 300)) : [];
  add(id, `${title} (${((Date.now() - t) / 1000).toFixed(0)} s)`, status, items, r.error ? String(r.error.message) : lines.filter(Boolean).slice(-1)[0]?.slice(0, 200) || "");
}
if (process.env.QA_SKIP_SWIFT === "1") add("swift-tests", "Swift tests (./script/test.sh)", "skip", [], "QA_SKIP_SWIFT=1");
else run("swift-tests", "Swift tests (./script/test.sh)", "./script/test.sh", [], {timeout: 1500000});
{
  const dir = path.join(repo, "BrowserExtension/tests");
  const files = fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => f.endsWith(".test.mjs")).map((f) => path.join("BrowserExtension/tests", f)) : [];
  if (!files.length) add("browser-tests", "Browser extension tests", "skip", [], "no test files");
  else run("browser-tests", "Browser extension tests", "node", ["--test", ...files]);
}

// (e) docs rule consistency (cheap)
{
  const bad = [], warn = [];
  try {
    const instr = fs.readFileSync(path.join(repo, "Sources/Orc/Services/AgentInstructions.swift"), "utf8");
    for (const p of knownPermissions || []) if (!instr.includes(p)) warn.push(`permission "${p}" is not described in AgentInstructions.swift (fine for host-internal ones)`);
    const docs = fs.readdirSync(path.join(repo, "docs")).filter((f) => f.endsWith(".md"));
    const text = ["CLAUDE.md", "AGENTS.local.md", ...docs.map((f) => "docs/" + f)].filter((f) => exists(path.join(repo, f))).map((f) => fs.readFileSync(path.join(repo, f), "utf8")).join("\n");
    for (const f of [...text.matchAll(/`((?:docs|script|Sources)\/[\w./-]+\.(?:md|sh|swift|mjs))`/g)].map((m) => m[1])) {
      if (!fs.existsSync(path.join(repo, f))) bad.push(`docs mention ${f}, which does not exist`);
    }
    const media = fs.readFileSync(path.join(repo, "docs/media.md"), "utf8");
    if (!/mediaManage/.test(media) || !/mediaManage/.test(instr)) bad.push("mediaManage is missing from docs/media.md or AgentInstructions.swift");
  } catch (e) { bad.push(`could not read docs: ${e.message}`); }
  add("docs", "Docs and rules consistency", bad.length ? "fail" : warn.length ? "warn" : "pass", [...new Set([...bad, ...warn])]);
}

// Result
const counts = {pass: 0, fail: 0, warn: 0, skip: 0};
for (const c of checks) counts[c.status]++;
const ok = counts.fail === 0;
const iso = new Date(started).toISOString();
const result = {time: iso, ok, durationMs: Date.now() - started, repo, counts, checks};
const runFile = path.join(qaDir, "runs", iso.replace(/:/g, "-") + ".json");
fs.mkdirSync(path.dirname(runFile), {recursive: true});
fs.writeFileSync(runFile, JSON.stringify(result, null, 2));

const failed = checks.filter((c) => c.status === "fail");
const summary = ok ? `All ${checks.length - counts.skip} checks passed${counts.warn ? `, ${counts.warn} warning${counts.warn > 1 ? "s" : ""}` : ""}${counts.skip ? `, ${counts.skip} skipped` : ""}`
  : `${failed.length} of ${checks.length} checks failed: ${failed.map((c) => c.id).join(", ")}`;
appendLog({
  time: iso, kind: "qa-run", summary, files: [runFile], result: ok ? "pass" : "fail",
  details: {counts, durationMs: result.durationMs, checks: checks.map((c) => ({id: c.id, title: c.title, status: c.status, note: c.note, items: c.items.slice(0, 30)}))},
});

const mark = {pass: "PASS", fail: "FAIL", warn: "WARN", skip: "SKIP"};
console.log(`\nQA ${iso}  ${ok ? "OK" : "FAILED"}\n`);
for (const c of checks) {
  console.log(`[${mark[c.status]}] ${c.title}${c.note && c.status !== "pass" ? `  (${c.note})` : ""}`);
  for (const i of c.items.slice(0, 15)) console.log(`       ${i}`);
  if (c.items.length > 15) console.log(`       ... ${c.items.length - 15} more in the run file`);
}
console.log(`\n${summary}\nRun file: ${runFile}`);
process.exit(ok ? 0 : 1);
