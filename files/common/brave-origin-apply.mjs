#!/usr/bin/env node
import { existsSync, mkdirSync, readFileSync, readlinkSync, renameSync, writeFileSync } from "node:fs";
import path from "node:path";

const [profileDir, ...patchDirs] = process.argv.slice(2);
if (!profileDir || patchDirs.length === 0) {
  console.error("Usage: brave-origin-apply.mjs <profile-dir> <patch-dir> [override-dir...]");
  process.exit(1);
}

function isProfileRunning(dir) {
  const lockPath = path.join(dir, "SingletonLock");
  let target = "";
  try {
    target = readlinkSync(lockPath);
  } catch {
    return false;
  }
  const match = target.match(/-(\d+)$/);
  if (!match) return false;
  const pid = Number.parseInt(match[1], 10);
  if (!Number.isFinite(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

if (isProfileRunning(profileDir)) {
  console.error(`brave-origin-apply: close Brave Origin on ${profileDir} first (it rewrites preferences on exit)`);
  process.exit(1);
}

function merge(target, source) {
  for (const [key, value] of Object.entries(source)) {
    if (value && typeof value === "object" && !Array.isArray(value)) {
      if (!target[key] || typeof target[key] !== "object" || Array.isArray(target[key])) {
        target[key] = {};
      }
      merge(target[key], value);
    } else {
      target[key] = value;
    }
  }
  return target;
}

function applyPatches(targetPath, filename) {
  let doc = {};
  if (existsSync(targetPath)) {
    doc = JSON.parse(readFileSync(targetPath, "utf8"));
  }
  let applied = false;
  for (const dir of patchDirs) {
    const patchPath = path.join(dir, filename);
    if (!existsSync(patchPath)) continue;
    merge(doc, JSON.parse(readFileSync(patchPath, "utf8")));
    applied = true;
  }
  if (!applied) return;
  mkdirSync(path.dirname(targetPath), { recursive: true, mode: 0o700 });
  const tmpPath = `${targetPath}.tmp.${process.pid}`;
  writeFileSync(tmpPath, JSON.stringify(doc), { mode: 0o600 });
  renameSync(tmpPath, targetPath);
  console.log(`✓ Updated ${targetPath}`);
}

applyPatches(path.join(profileDir, "Default", "Preferences"), "preferences.json");
applyPatches(path.join(profileDir, "Local State"), "local-state.json");
