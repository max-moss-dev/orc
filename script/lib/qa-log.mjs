// Shared writer for the QA log. Used by script/qa.sh (through qa.mjs) and script/qa-log.sh.
// Appends one JSON line to <QA>/log.jsonl and refreshes the copy the "QA Log" mini app reads
// (OrcPM/Data/qa-log/log.jsonl, the app's ORC_APP_DATA, since a backend cannot read outside its data folder).
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {fileURLToPath} from "node:url";

export const KINDS = ["qa-run", "fix", "note"];
export const root = process.env.ORC_PM_ROOT || path.join(os.homedir(), "Library", "Application Support", "OrcPM");
export const qaDir = process.env.QA_HOME || path.join(root, "QA");
export const dataDir = path.join(root, "Data", "qa-log");

export function appendLog(entry) {
  if (!KINDS.includes(entry.kind)) throw new Error(`kind must be one of ${KINDS.join(", ")}`);
  const line = JSON.stringify({
    time: entry.time || new Date().toISOString(),
    kind: entry.kind,
    summary: String(entry.summary || "").slice(0, 500),
    files: entry.files || [],
    result: entry.result || null,
    ...(entry.details ? {details: entry.details} : {}),
  });
  fs.mkdirSync(qaDir, {recursive: true});
  const log = path.join(qaDir, "log.jsonl");
  fs.appendFileSync(log, line + "\n");
  fs.mkdirSync(dataDir, {recursive: true});
  fs.copyFileSync(log, path.join(dataDir, "log.jsonl"));
  return JSON.parse(line);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [kind, summary, ...files] = process.argv.slice(2);
  if (!kind || !summary) {
    console.error("usage: script/qa-log.sh <qa-run|fix|note> <summary> [files...]");
    process.exit(2);
  }
  try {
    const e = appendLog({kind, summary, files: files.map((f) => path.resolve(f) === f ? f : f), result: kind === "fix" ? "fixed" : null});
    console.log(`logged ${e.kind}: ${e.summary}`);
  } catch (err) {
    console.error(err.message);
    process.exit(2);
  }
}
