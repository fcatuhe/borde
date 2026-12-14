#!/usr/bin/env node
// Enables the shared francois.idle plugin and configures battery-only idle
// suspend (10 min on battery, never on AC) in ~/.config/omarchy/shell.json
// without overwriting host-local bar, dock, or other plugin settings.
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

const shellJsonPath = process.env.OMARCHY_SHELL_JSON || join(homedir(), ".config/omarchy/shell.json");
const stockShellJsonPath = "/usr/share/omarchy/config/omarchy/shell.json";

const sourcePath = existsSync(shellJsonPath) ? shellJsonPath : stockShellJsonPath;
if (!existsSync(sourcePath)) {
  process.exit(0);
}

const curText = existsSync(shellJsonPath) ? readFileSync(shellJsonPath, "utf8") : "";
const config = JSON.parse(readFileSync(sourcePath, "utf8"));

const addUnique = (arr, value) => {
  const list = Array.isArray(arr) ? [...arr] : [];
  if (!list.includes(value)) list.push(value);
  return list;
};

config.cloneSourceRestores = addUnique(config.cloneSourceRestores, "francois.idle");
config.disabledPlugins = addUnique(config.disabledPlugins, "omarchy.idle");

const plugins = Array.isArray(config.plugins) ? [...config.plugins] : [];
if (!plugins.some((entry) => entry && typeof entry === "object" && entry.id === "francois.idle")) {
  plugins.push({ id: "francois.idle" });
}
config.plugins = plugins;

const idle = config.idle && typeof config.idle === "object" && !Array.isArray(config.idle)
  ? { ...config.idle }
  : {};
if (typeof idle.screensaver !== "number") idle.screensaver = 150;
if (typeof idle.lock !== "number") idle.lock = 300;
idle.suspend = 0;
idle.suspendOnBattery = 600;
config.idle = idle;

const nextText = `${JSON.stringify(config, null, 2)}\n`;
if (nextText !== curText) {
  mkdirSync(dirname(shellJsonPath), { recursive: true });
  const tmp = `${shellJsonPath}.tmp.${process.pid}`;
  writeFileSync(tmp, nextText, { mode: 0o600 });
  chmodSync(tmp, 0o600);
  renameSync(tmp, shellJsonPath);
}
