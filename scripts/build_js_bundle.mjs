#!/usr/bin/env node
/**
 * Build script: Concatenate and minify custom JS files into a single bundle.
 *
 * Usage:
 *   node scripts/build_js_bundle.mjs            # build (minified if esbuild available)
 *   node scripts/build_js_bundle.mjs --verify   # verify bundle (syntax check + size report)
 *
 * The file order matches index.erb exactly. Source files are kept for
 * development and testing; the bundle is the production artifact loaded
 * by index.erb in Docker.
 *
 * When esbuild is not available (e.g., inside Docker), the script falls
 * back to plain concatenation (still reduces 68 HTTP requests to 1).
 */
import { readFileSync, writeFileSync } from "fs";
import { join, dirname } from "path";
import { fileURLToPath } from "url";

const __dirname = dirname(fileURLToPath(import.meta.url));
const PUBLIC_DIR = join(__dirname, "..", "docker", "services", "ruby", "public");
const OUT_FILE = join(PUBLIC_DIR, "js", "monadic.bundle.min.js");

// File order must match index.erb script tags exactly.
//
// Ordering invariant: monadic-fetch.js and monadic-ws.js are placed
// immediately after debug-config.js so any later file can safely
// reference window.monadicFetch / window.safeWsSend at load time
// (not only lazily inside event handlers). Enforced by
// test/frontend/bundle-order.test.js — keep both helpers above any
// file that calls them.
const FILES = [
  "js/debug-config.js",
  "js/monadic/monadic-fetch.js",
  "js/monadic/monadic-ws.js",
  "js/monadic/lazy-loader.js",
  "js/monadic/syntax-highlight.js",
  "js/monadic/tts-tag-sanitizer.js",
  "js/monadic/tts-provider.js",
  // text-utils.js defines the canonical window.escapeHtml and must precede
  // every consumer (markdown-renderer.js, card-renderer.js, ...).
  // html-sanitizer.js defines window.sanitizeModelHtml (DOMPurify wrapper)
  // and must precede card-renderer.js / ws-message-renderer.js.
  "js/monadic/text-utils.js",
  "js/monadic/html-sanitizer.js",
  // tooltip.js defines window.MonadicTip, used by the cards, the alerts,
  // the workflow viewer and the work screen.
  "js/monadic/tooltip.js",
  // dialog.js defines window.MonadicDialog, the modal dialogs on <dialog>.
  "js/monadic/dialog.js",
  "js/monadic/markdown-renderer.js",
  "js/monadic/markdown-stream.js",
  "js/monadic/saved-settings.js",
  "js/monadic/storage-helper.js",
  "js/monadic/theme-manager.js",
  "js/monadic/theme-ui.js",
  "js/monadic/model_spec.js",
  "js/monadic/reasoning-mapper.js",
  "js/monadic/reasoning-labels.js",
  "js/monadic/reasoning-ui-manager.js",
  "js/monadic/model_loader.js",
  "js/monadic/version-utils.js",
  "js/monadic/cards.js",
  "js/monadic/card-renderer.js",
  "js/monadic/spoken-card.js",
  "js/monadic/session_state.js",
  "js/monadic/model_utils.js",
  "js/monadic/model-capabilities.js",
  "js/monadic/json-tree-toggle.js",
  "js/monadic/status-bar.js",
  "js/monadic/alert-manager.js",
  "js/monadic/utilities.js",
  "js/monadic/badge-renderer.js",
  "js/monadic/shims.js",
  "js/monadic/ui-config.js",
  "js/monadic/ui-state.js",
  "js/monadic/error-handler.js",
  "js/monadic/dom-helpers.js",
  "js/monadic/disclosure.js",
  "js/monadic/layout-controller.js",
  "js/monadic/column-jump.js",
  "js/monadic/main-tabs.js",
  "js/monadic/ui-utilities.js",
  "js/monadic/workflow-viewer.js",
  "js/monadic/form-handlers.js",
  "js/monadic/ws-audio-constants.js",
  "js/monadic/abc-player.js",
  "js/monadic/ws-content-renderer.js",
  "js/monadic/ws-auto-speech.js",
  "js/monadic/ws-audio-playback.js",
  "js/monadic/ws-audio-queue.js",
  "js/monadic/ws-sts-playback.js",
  "js/monadic/ws-sts-usage.js",
  "js/monadic/live-conversation.js",
  "js/monadic/ws-ui-helpers.js",
  "js/monadic/ws-app-data-handlers.js",
  "js/monadic/ws-message-renderer.js",
  "js/monadic/ws-ai-user-handler.js",
  "js/monadic/ws-session-handler.js",
  "js/monadic/ws-tts-handler.js",
  "js/monadic/ws-privacy-handler.js",
  "js/monadic/ws-vocabulary-handler.js",
  "js/monadic/ws-connection-handler.js",
  "js/monadic/ws-thinking-handler.js",
  "js/monadic/ws-tool-handler.js",
  "js/monadic/ws-error-handler.js",
  "js/monadic/ws-info-handler.js",
  "js/monadic/ws-streaming-handler.js",
  "js/monadic/ws-html-handler.js",
  "js/monadic/ws-fragment-handler.js",
  "js/monadic/ws-reconnect-handler.js",
  "js/monadic/ws-visibility-handler.js",
  "js/monadic/background-reply.js",
  "js/monadic/work-screen.js",
  "js/monadic/workbench-pointer.js",
  "js/monadic/workbench-pan.js",
  "js/monadic/workbench-pdf.js",
  "js/monadic/workbench-whiteboard.js",
  "js/monadic/workbench-render.js",
  "js/monadic/render-registry.js",
  "js/monadic/workbench-places.js",
  "js/monadic/workbench-turn.js",
  "js/monadic/workbench-terminal.js",
  "js/monadic/workbench.js",
  "js/monadic/ws-audio-handler.js",
  "js/monadic/ws-ping.js",
  "js/monadic/ws-tab-id.js",
  "js/monadic/ws-tool-status-ui.js",
  "js/monadic/ws-input-handler.js",
  "js/monadic/vocabulary-panel.js",
  "js/monadic/library-panel.js",
  "js/monadic/own-instructions.js",
  "js/monadic/first-reply.js",
  "js/monadic/word-table.js",
  "js/monadic/short-paths.js",
  "js/monadic/row-menu.js",
  "js/monadic/menu-panels.js",
  "js/monadic/app-tools.js",
  "js/monadic/shared-folder-panel.js",
  "js/monadic/history-panel.js",
  "js/monadic/websocket-handlers.js",
  "js/monadic/second-opinion.js",
  "js/monadic/browser-press.js",
  "js/monadic/code-run-consent.js",
  "js/monadic/common-ground.js",
  "js/monadic/websocket.js",
  "js/monadic/tts.js",
  "js/monadic/stt-gate.js",
  "js/monadic/thinking-effort-link.js",
  "js/monadic/recording.js",
  "js/syntax-theme-handler.js",
  "js/i18n/translations.js",
  "js/monadic/pdf_export.js",
  "js/monadic.js",
  "js/monadic-improvements.js",
];

/**
 * Try to load esbuild. Returns null if not available.
 */
async function tryLoadEsbuild() {
  try {
    const mod = await import("esbuild");
    return mod;
  } catch {
    return null;
  }
}

async function build() {
  const parts = [];
  let totalSourceSize = 0;

  for (const relPath of FILES) {
    const absPath = join(PUBLIC_DIR, relPath);
    const src = readFileSync(absPath, "utf8");
    totalSourceSize += Buffer.byteLength(src, "utf8");
    // Separator comment aids debugging; stripped by minifier
    parts.push(`/* === ${relPath} === */`);
    parts.push(src);
  }

  const concatenated = parts.join(";\n");

  // Try minification with esbuild; fall back to concatenation-only
  const esbuild = await tryLoadEsbuild();
  let code;
  let minified = false;

  if (esbuild) {
    const result = esbuild.transformSync(concatenated, {
      minify: true,
      target: "es2020",
      keepNames: true,
    });
    code = result.code;
    minified = true;
  } else {
    console.log("Note: esbuild not available, using concatenation only (no minification)");
    code = concatenated;
  }

  writeFileSync(OUT_FILE, code);

  const bundleSize = Buffer.byteLength(code, "utf8");
  const ratio = ((1 - bundleSize / totalSourceSize) * 100).toFixed(1);

  console.log(`Bundle: ${FILES.length} files`);
  console.log(`Source: ${(totalSourceSize / 1024).toFixed(0)} KB`);
  console.log(`Output: ${(bundleSize / 1024).toFixed(0)} KB (${ratio}% reduction${minified ? ", minified" : ", concatenated only"})`);
  console.log(`Written: ${OUT_FILE}`);

  return { totalSourceSize, bundleSize };
}

async function verify() {
  const esbuild = await tryLoadEsbuild();
  try {
    const src = readFileSync(OUT_FILE, "utf8");
    if (esbuild) {
      // Syntax check via esbuild transform (will throw on invalid JS)
      esbuild.transformSync(src, { minify: false, target: "es2020" });
      console.log(`Verify: ${OUT_FILE} is valid JavaScript (esbuild syntax check)`);
    } else {
      // Basic check: file is non-empty
      console.log(`Verify: ${OUT_FILE} exists (esbuild not available for syntax check)`);
    }
    console.log(`Size: ${(Buffer.byteLength(src, "utf8") / 1024).toFixed(0)} KB`);
    return true;
  } catch (e) {
    console.error(`Verify FAILED: ${e.message}`);
    process.exit(1);
  }
}

const args = process.argv.slice(2);
if (args.includes("--verify")) {
  await verify();
} else {
  await build();
}
