#!/usr/bin/env node
// Merges shared telemetry-off and minimal-noise defaults into Claude Code,
// Codex CLI, Antigravity CLI (agy), and Pi user configs without clobbering
// host-local keys (themes, hooks, permissions, trusted projects, models, etc.).
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

const home = homedir();

// Claude Code reads `env` from ~/.claude/settings.json at startup (and it
// overrides shell env, so global [env] stays clean). Keep the explicit flags
// alongside CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC so individual opt-outs
// still hold if the umbrella flag's scope ever narrows.
const CLAUDE_DEFAULTS = {
  spinnerTipsEnabled: false,
  feedbackSurveyRate: 0,
  awaySummaryEnabled: false,
  autoInstallIdeExtension: false,
  disableRemoteControl: true,
  disableDeepLinkRegistration: "disable",
  attribution: {
    commit: "",
    pr: "",
    sessionUrl: false,
  },
  env: {
    DO_NOT_TRACK: "1",
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: "1",
    DISABLE_TELEMETRY: "1",
    DISABLE_ERROR_REPORTING: "1",
    DISABLE_FEEDBACK_COMMAND: "1",
    CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY: "1",
    CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL: "1",
    CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL: "1",
    DISABLE_AUTOUPDATER: "1",
    DISABLE_UPDATES: "1",
    DISABLE_UPGRADE_COMMAND: "1",
    DISABLE_EXTRA_USAGE_COMMAND: "1",
    DISABLE_INSTALL_GITHUB_APP_COMMAND: "1",
    DISABLE_COST_WARNINGS: "1",
  },
};

const CODEX_DEFAULTS = {
  "": {
    check_for_update_on_startup: false,
    suppress_unstable_features_warning: true,
  },
  analytics: {
    enabled: false,
  },
  feedback: {
    enabled: false,
  },
  otel: {
    exporter: "none",
    trace_exporter: "none",
    metrics_exporter: "none",
    log_user_prompt: false,
    log_agent_responses: false,
    log_guardian_assessments: false,
  },
  notice: {
    hide_rate_limit_model_nudge: true,
    hide_full_access_warning: true,
    hide_gpt5_1_migration_prompt: true,
    "hide_gpt-5.1-codex-max_migration_prompt": true,
  },
  tui: {
    show_tooltips: false,
    auto_recap: false,
    recap_2026_seen: true,
    show_server_version_notice: false,
  },
  features: {
    in_app_updates: false,
    suppress_model_change_announcements: true,
    recommended_plugins: false,
    tool_suggest: false,
  },
};

// Note: Antigravity's Enable Telemetry setting is stored on the Google account
// (toggle once via `/config` in `agy`), not in settings.json; the CLI strips
// any `enableTelemetry` key from settings.json on save.
const AGY_DEFAULTS = {
  showTips: false,
  showFeedbackSurvey: false,
};

// Pi's interactive version-check skip has no settings.json key, so it lives in
// borde's global [env] as PI_SKIP_VERSION_CHECK=1.
const PI_DEFAULTS = {
  enableAnalytics: false,
  quietStartup: true,
  collapseChangelog: true,
  warnings: {
    anthropicExtraUsage: false,
  },
  notices: {
    cacheMisses: false,
    cacheWarming: false,
    compactionCosts: false,
    reasoningDrops: false,
  },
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

function commandExists(name) {
  return spawnSync("sh", ["-c", 'command -v "$1" >/dev/null 2>&1', "--", name]).status === 0;
}

function writeAtomicIfChanged(filePath, nextText) {
  const curText = existsSync(filePath) ? readFileSync(filePath, "utf8") : "";
  if (nextText === curText) return false;
  mkdirSync(dirname(filePath), { recursive: true });
  const tmp = `${filePath}.tmp.${process.pid}`;
  writeFileSync(tmp, nextText, { mode: 0o600 });
  chmodSync(tmp, 0o600);
  renameSync(tmp, filePath);
  return true;
}

function mergeJsonFile(filePath, defaults) {
  const existing = existsSync(filePath) ? JSON.parse(readFileSync(filePath, "utf8")) : {};
  const merged = deepMerge(existing, defaults);
  return writeAtomicIfChanged(filePath, `${JSON.stringify(merged, null, 2)}\n`);
}

function formatTomlKey(key) {
  return /^[A-Za-z0-9_-]+$/.test(key) ? key : JSON.stringify(key);
}

function formatTomlValue(value) {
  if (typeof value === "boolean" || typeof value === "number") return String(value);
  if (typeof value === "string") return JSON.stringify(value);
  throw new Error(`Unsupported TOML value type: ${typeof value}`);
}

function parseTomlHeader(line) {
  const trimmed = line.trim();
  if (!trimmed.startsWith("[") || trimmed.startsWith("[[")) return null;
  let inQuote = false;
  let end = -1;
  for (let i = 0; i < trimmed.length; i += 1) {
    const ch = trimmed[i];
    if (ch === '"' && trimmed[i - 1] !== "\\") inQuote = !inQuote;
    else if (ch === "]" && !inQuote) {
      end = i;
      break;
    }
  }
  if (end === -1) return null;
  const rest = trimmed.slice(end + 1).trim();
  if (rest && !rest.startsWith("#")) return null;
  return trimmed.slice(1, end).trim();
}

function parseTomlKey(line) {
  const trimmed = line.trim();
  if (!trimmed || trimmed.startsWith("#") || trimmed.startsWith("[")) return null;
  const quoted = trimmed.match(/^"((?:\\.|[^"\\])*)"\s*=/);
  if (quoted) return JSON.parse(`"${quoted[1]}"`);
  const single = trimmed.match(/^'([^']*)'\s*=/);
  if (single) return single[1];
  const bare = trimmed.match(/^([A-Za-z0-9_-]+)\s*=/);
  if (bare) return bare[1];
  return null;
}

function mergeTomlText(curText, sectionsOverlay) {
  const rawLines = curText ? curText.replace(/\r\n/g, "\n").split("\n") : [];
  while (rawLines.length > 0 && rawLines[rawLines.length - 1] === "") rawLines.pop();

  const blocks = [];
  let current = { header: "", lines: [] };
  blocks.push(current);

  for (const line of rawLines) {
    const header = parseTomlHeader(line);
    if (header !== null) {
      current = { header, lines: [line] };
      blocks.push(current);
    } else {
      current.lines.push(line);
    }
  }

  for (const block of blocks) {
    while (block.lines.length > 0 && block.lines[block.lines.length - 1].trim() === "") {
      block.lines.pop();
    }
  }

  for (const [section, entries] of Object.entries(sectionsOverlay)) {
    let block = blocks.find((b) => b.header === section);
    if (!block) {
      block = { header: section, lines: section ? [`[${section}]`] : [] };
      if (section === "") blocks.unshift(block);
      else blocks.push(block);
    }

    for (const [key, value] of Object.entries(entries)) {
      const rendered = `${formatTomlKey(key)} = ${formatTomlValue(value)}`;
      const startIdx = block.header ? 1 : 0;
      let replaced = false;
      for (let i = startIdx; i < block.lines.length; i += 1) {
        if (parseTomlKey(block.lines[i]) === key) {
          block.lines[i] = rendered;
          replaced = true;
          break;
        }
      }
      if (!replaced) block.lines.push(rendered);
    }
  }

  const nonEmpty = blocks.filter((b) => b.lines.length > 0);
  return `${nonEmpty.map((b) => b.lines.join("\n")).join("\n\n")}\n`;
}

function mergeCodexFile(filePath, defaults) {
  const curText = existsSync(filePath) ? readFileSync(filePath, "utf8") : "";
  const nextText = mergeTomlText(curText, defaults);
  return writeAtomicIfChanged(filePath, nextText);
}

function parseOnlyArg(argv) {
  const idx = argv.indexOf("--only");
  if (idx === -1) return { explicit: false, set: new Set(["claude", "codex", "agy", "pi"]) };
  const raw = argv[idx + 1] || "";
  return {
    explicit: true,
    set: new Set(
      raw
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean),
    ),
  };
}

const { explicit, set: targets } = parseOnlyArg(process.argv.slice(2));

if (targets.has("claude")) {
  const claudeDir = process.env.CLAUDE_CONFIG_DIR || join(home, ".claude");
  const claudePath = process.env.CLAUDE_SETTINGS_PATH || join(claudeDir, "settings.json");
  mergeJsonFile(claudePath, CLAUDE_DEFAULTS);
}

if (targets.has("codex")) {
  const codexDir = process.env.CODEX_HOME || join(home, ".codex");
  const codexPath = process.env.CODEX_CONFIG_PATH || join(codexDir, "config.toml");
  mergeCodexFile(codexPath, CODEX_DEFAULTS);
}

if (targets.has("agy")) {
  const agyPath =
    process.env.AGY_SETTINGS_PATH || join(home, ".gemini", "antigravity-cli", "settings.json");
  mergeJsonFile(agyPath, AGY_DEFAULTS);
}

if (targets.has("pi")) {
  const piDir = process.env.PI_CODING_AGENT_DIR || join(home, ".pi", "agent");
  const piPath = process.env.PI_SETTINGS_PATH || join(piDir, "settings.json");
  // Avoid creating an orphan ~/.pi directory on hosts where pi is not installed.
  if (explicit || process.env.PI_SETTINGS_PATH || existsSync(piDir) || commandExists("pi")) {
    mergeJsonFile(piPath, PI_DEFAULTS);
  }
}
