#!/usr/bin/env node
// Checks host-specific manual post-bootstrap actions (logins, encrypted creds,
// and account-level toggles that cannot be configured in local files) and prints
// only what is still pending. Pass `--all` to show completed checks too.
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const home = homedir();
const showAll = process.argv.includes("--all");
const activeEnvs = new Set(
  (process.env.MISE_ENV || "")
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean),
);
const isVps = activeEnvs.has("vps") || activeEnvs.has("fc-vps") || activeEnvs.has("azade-vps");

function hasCmd(name) {
  return spawnSync("sh", ["-c", 'command -v "$1" >/dev/null 2>&1', "--", name]).status === 0;
}

function cmdOk(cmd, args) {
  return spawnSync(cmd, args, { stdio: "ignore" }).status === 0;
}

function nonEmptyJsonObject(filePath) {
  if (!existsSync(filePath)) return false;
  try {
    const parsed = JSON.parse(readFileSync(filePath, "utf8"));
    return typeof parsed === "object" && parsed !== null && Object.keys(parsed).length > 0;
  } catch {
    return false;
  }
}

const checks = [];

if (hasCmd("claude")) {
  const claudeDir = process.env.CLAUDE_CONFIG_DIR || join(home, ".claude");
  checks.push({
    label: "Claude Code login",
    done: Boolean(process.env.ANTHROPIC_API_KEY) || existsSync(join(claudeDir, ".credentials.json")),
    action: "claude auth login",
  });
}

if (hasCmd("codex")) {
  const codexDir = process.env.CODEX_HOME || join(home, ".codex");
  checks.push({
    label: "Codex CLI login",
    done: Boolean(process.env.OPENAI_API_KEY) || existsSync(join(codexDir, "auth.json")),
    action: "codex login",
  });
}

let agyLoggedIn = true;
if (hasCmd("agy")) {
  const agyDir = process.env.AGY_CONFIG_DIR || join(home, ".gemini", "antigravity-cli");
  agyLoggedIn =
    Boolean(process.env.GEMINI_API_KEY) ||
    existsSync(join(agyDir, "antigravity-oauth-token"));
  checks.push({
    label: "Antigravity CLI (agy) login",
    done: agyLoggedIn,
    action: "agy login",
  });
}

if (hasCmd("pi")) {
  const piDir = process.env.PI_CODING_AGENT_DIR || join(home, ".pi", "agent");
  checks.push({
    label: "Pi provider login",
    done: nonEmptyJsonObject(join(piDir, "auth.json")),
    action: "pi  # then /login",
  });
}

if (hasCmd("gh")) {
  checks.push({
    label: "GitHub CLI (gh) login",
    done: cmdOk("gh", ["auth", "status"]),
    action: "gh auth login",
  });
}

if (isVps && hasCmd("bw")) {
  checks.push({
    label: "VPS Bitwarden credstore",
    done: existsSync(join(home, ".config", "credstore.encrypted", "bw-master.cred")),
    action:
      "bw login && systemd-creds encrypt --user --name=bw-master - ~/.config/credstore.encrypted/bw-master.cred && mise bootstrap --only task && systemctl --user restart dev.mise.paseo",
  });
}

if (hasCmd("gog")) {
  const res = spawnSync("gog", ["auth", "list"], { encoding: "utf8" });
  const hasToken = res.status === 0 && res.stdout.trim().length > 0;
  checks.push({
    label: "gog OAuth token",
    done: hasToken,
    action: "mise run gog:import-from-bitwarden",
  });
}

if (
  activeEnvs.has("fc-macbook-air") &&
  process.platform === "darwin" &&
  existsSync("/Applications/Google Chrome.app")
) {
  const res = spawnSync("profiles", ["list"], { encoding: "utf8" });
  const installed = res.status === 0 && res.stdout.includes("dev.borde.chrome.disable-ai");
  checks.push({
    label: "Chrome disable-AI configuration profile",
    done: installed,
    action: "mise run chrome:disable-ai",
  });
}

const accountChecks = [];
if (hasCmd("agy")) {
  accountChecks.push({
    label: "Antigravity account telemetry (once per Google account; already off for Workspace)",
    action: "agy -> /config -> Enable Telemetry: off",
    // Cannot be read locally (stored on Google account); only show by default on
    // fresh hosts before `agy login` so recurring `mise bootstrap --update` stays quiet.
    showOnDefault: !agyLoggedIn,
  });
}

const pending = checks.filter((c) => !c.done);
const pendingAccountChecks = accountChecks.filter((a) => a.showOnDefault);

if (showAll) {
  console.log("Manual bootstrap checklist:");
  for (const c of checks) {
    const mark = c.done ? "[x]" : "[ ]";
    console.log(`  ${mark} ${c.label}${c.done ? "" : `  ->  ${c.action}`}`);
  }
  for (const a of accountChecks) {
    console.log(`  [!] ${a.label}  ->  ${a.action}`);
  }
} else if (pending.length > 0 || pendingAccountChecks.length > 0) {
  console.log("Manual steps remaining:");
  for (const c of pending) {
    console.log(`  [ ] ${c.label}  ->  ${c.action}`);
  }
  for (const a of pendingAccountChecks) {
    console.log(`  [!] ${a.label}  ->  ${a.action}`);
  }
}
