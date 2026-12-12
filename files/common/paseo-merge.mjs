#!/usr/bin/env node
// Merges shared non-provider Paseo defaults into ~/.paseo/config.json without
// overwriting host-local keys (daemon.listen, daemon.hostnames, plugins, agents.providers, features.dictation).
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

const paseoDir = process.env.PASEO_HOME || join(homedir(), ".paseo");
const configPath = join(paseoDir, "config.json");

const DEFAULTS = {
  version: 1,
  daemon: {
    mcp: { injectIntoAgents: true },
    usage: { enabled: true },
    browserTools: { enabled: true },
    autoArchiveAfterMerge: true,
    relay: { enabled: false },
  },
  app: { baseUrl: "https://app.paseo.sh" },
  pluginsEnabled: true,
  agents: { resumeOnStartup: true },
};

function isObj(v) {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function deepMerge(base, overlay) {
  const out = { ...base };
  for (const [k, v] of Object.entries(overlay)) {
    if (isObj(out[k]) && isObj(v)) out[k] = deepMerge(out[k], v);
    else out[k] = structuredClone(v);
  }
  return out;
}

const existing = existsSync(configPath) ? JSON.parse(readFileSync(configPath, "utf8")) : {};
const merged = deepMerge(existing, DEFAULTS);
const nextText = `${JSON.stringify(merged, null, 2)}\n`;
const curText = existsSync(configPath) ? readFileSync(configPath, "utf8") : "";

if (nextText !== curText) {
  mkdirSync(dirname(configPath), { recursive: true });
  const tmp = `${configPath}.tmp.${process.pid}`;
  writeFileSync(tmp, nextText, { mode: 0o600 });
  chmodSync(tmp, 0o600);
  renameSync(tmp, configPath);
}
