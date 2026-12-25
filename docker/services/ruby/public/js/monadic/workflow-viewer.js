/**
 * Workflow Viewer — Floating Panel
 *
 * Visualises each MDSL app's internal pipeline as an interactive node graph
 * using maxGraph. Rendered inside a draggable, resizable floating panel.
 */

/* global maxgraph */

const WorkflowViewer = (function () {
  'use strict';

  let Graph, HierarchicalLayout, Rectangle, Point;

  // ── State ────────────────────────────────────────────────────
  let graph = null;
  let panelEl = null;
  let container = null;
  let currentApp = null;
  let pendingApp = null;
  let currentData = null;

  // A message in the viewer (loading, or a failure), translated and set as
  // text: what went wrong is not shown.
  function showMessage(iconClass, key, fallback) {
    if (!container) return;
    var text = fallback;
    if (typeof i18next !== 'undefined' && i18next.t) {
      var v = i18next.t(key);
      if (v && v !== key) text = v;
    }
    var box = document.createElement('div');
    box.className = 'workflow-viewer-message';
    var icon = document.createElement('i');
    icon.className = iconClass;
    box.append(icon, document.createTextNode(text));
    container.replaceChildren(box);
  }
  let expandedGroups = {};
  let tooltip = null;
  let initialised = false;
  let viewStates = {};       // Per-app saved view: { scale, tx, ty }
  let skipNextResize = false; // Suppress ResizeObserver after view restore
  let themeHandler = null;   // Stored for cleanup in destroy()
  let settingHandler = null; // Stored for cleanup in destroy()
  let additionalHandler = null; // Stored for cleanup in destroy()
  let additionalShown = false; // Whether the diagram drawn names an additional system prompt
  let cellsByType = {};      // { 'input': cell, 'model': cell, ... }
  let toolCells = [];        // The boxes of tools, in the order drawn
  let edgesByKey = {};       // { 'input→prompt': edgeCell, ... }
  let activeStage = null;    // Current highlight stage
  let activeTool = null;     // Currently executing tool name
  let needsRefreshOnOpen = false; // Deferred graph refresh (e.g. theme changed while hidden)

  // ── Colours ──────────────────────────────────────────────────
  function colours() {
    var style = getComputedStyle(document.documentElement);
    var v = function (n, fb) { return style.getPropertyValue(n).trim() || fb; };
    var dk = document.documentElement.getAttribute('data-theme') === 'dark' ||
             document.documentElement.classList.contains('dark-theme');
    return {
      input:    dk ? '#1e3a5f' : '#dbeafe',  response:   dk ? '#1e3a5f' : '#dbeafe',
      prompt:   dk ? '#3b1f5e' : '#ede9fe',  model:      dk ? '#1a3a2a' : '#dcfce7',
      tool:     dk ? '#4a2c1a' : '#ffedd5',  toolGroup:  dk ? '#3d2a14' : '#fff7ed',
      agent:    dk ? '#3b1a1a' : '#fee2e2',  feature:    dk ? '#2a2a2a' : '#f3f4f6',
      history:  dk ? '#3a3520' : '#fef9c3',
      speech:   dk ? '#134e4a' : '#ccfbf1',
      inputBdr:    dk ? '#3b82f6' : '#3b82f6',  responseBdr: dk ? '#3b82f6' : '#3b82f6',
      promptBdr:   dk ? '#8b5cf6' : '#7c3aed',  modelBdr:    dk ? '#22c55e' : '#16a34a',
      toolBdr:     dk ? '#f97316' : '#ea580c',  agentBdr:    dk ? '#ef4444' : '#dc2626',
      featureBdr:  dk ? '#6b7280' : '#9ca3af',  historyBdr:  dk ? '#eab308' : '#ca8a04',
      speechBdr:   dk ? '#14b8a6' : '#0d9488',
      text:    v('--text-primary', '#333'),
      textSub: dk ? '#9ca3af' : '#6b7280',
      edge:    dk ? '#6b7280' : '#9ca3af',
    };
  }

  var LEGEND = [
    { label: 'Input/Response', colour: '#3b82f6' },
    { label: 'Speech (STT/TTS)', colour: '#0d9488' },
    { label: 'Prompt',         colour: '#7c3aed' },
    { label: 'Model',          colour: '#16a34a' },
    { label: 'Tool',           colour: '#ea580c' },
    { label: 'Agent',          colour: '#dc2626' },
    { label: 'Feature',        colour: '#9ca3af' },
    { label: 'Context',        colour: '#ca8a04' }
  ];

  // ── View state save/restore ─────────────────────────────────

  // True when the graph's rendered bounds intersect the container viewport.
  // Guards the save/restore cycle against "blank view" poisoning: renders and
  // view-state snapshots that happen while the container is hidden/zero-size
  // (panel collapsed, mode switching, mid-animation) produce transforms that
  // place the content off-screen; validating here lets callers fall back to a
  // fresh fit instead of showing (or memorising) an empty canvas.
  function viewShowsContent() {
    if (!graph || !container) return false;
    var cw = container.clientWidth, ch = container.clientHeight;
    if (cw === 0 || ch === 0) return false;
    var b = graph.getGraphBounds();
    if (!b || b.width === 0 || b.height === 0) return false;
    return b.x < cw && b.y < ch && (b.x + b.width) > 0 && (b.y + b.height) > 0;
  }

  function saveViewState() {
    if (!graph || !currentApp) return;
    // Never memorise a state in which nothing is visible — restoring it later
    // would reproduce the blank view instead of fixing it.
    if (!viewShowsContent()) return;
    var view = graph.getView();
    viewStates[currentApp] = {
      scale: view.scale || 1,
      tx: (view.translate ? view.translate.x : 0),
      ty: (view.translate ? view.translate.y : 0),
      cw: container.clientWidth,
      ch: container.clientHeight
    };
  }

  function restoreViewState() {
    if (!graph || !currentApp || !viewStates[currentApp]) return false;
    var vs = viewStates[currentApp];
    // A view kept for a container of another size (the settings panel shown
    // again at its full height, the side panel opened or closed) would leave
    // the graph small in a corner or cut off: it is fitted afresh instead.
    if (Math.abs(container.clientWidth - vs.cw) > 2 || Math.abs(container.clientHeight - vs.ch) > 2) {
      delete viewStates[currentApp];
      return false;
    }
    graph.getView().scaleAndTranslate(vs.scale, vs.tx, vs.ty);
    // A saved state can still be wrong for the CURRENT container size (e.g.
    // captured in floating mode, restored inline). Report failure so the
    // caller falls back to fitGraphToContainer(); drop the stale entry.
    if (!viewShowsContent()) {
      delete viewStates[currentApp];
      return false;
    }
    return true;
  }

  // ── Expand/collapse ──────────────────────────────────────────
  function getExpanded() {
    return (currentApp && expandedGroups[currentApp]) || new Set();
  }
  function toggleGroup(key) {
    if (!currentApp) return;
    if (!expandedGroups[currentApp]) expandedGroups[currentApp] = new Set();
    var s = expandedGroups[currentApp];
    if (s.has(key)) s.delete(key); else s.add(key);
    refreshGraph();
  }
  function refreshGraph() {
    if (!currentData || !container || !Graph) return;
    cellsByType = {};
    edgesByKey = {};
    activeStage = null;
    // Preserve zoom level across expand/collapse rebuild
    var savedScale = graph ? (graph.getView().scale || 1) : null;
    container.innerHTML = '';
    createGraph();
    renderGraph(buildGraphData(currentData, getExpanded()), !!savedScale);
    // A diagram that grew or shrank takes the inline panel's new height
    // (and is fitted to it); else it is placed again at the preserved zoom.
    if (inlineHeightStale()) applyInlineHeight();
    else if (savedScale && graph) placeGraph(savedScale);
  }

  // Shows the diagram at scale: centred where it fits, from its top-left
  // edge where it does not (the rest is reached by dragging).
  function placeGraph(scale) {
    var view = graph.getView();
    view.scaleAndTranslate(1, 0, 0);
    var bounds = graph.getGraphBounds();
    if (!bounds || bounds.width === 0 || bounds.height === 0) return;
    var cw = container.clientWidth, ch = container.clientHeight;
    if (cw === 0 || ch === 0) return;
    var pad = 24;
    var spareW = cw / scale - bounds.width;
    var spareH = ch / scale - bounds.height;
    var tx = -bounds.x + (spareW >= 0 ? spareW / 2 : pad / scale);
    var ty = -bounds.y + (spareH >= 0 ? spareH / 2 : pad / scale);
    view.scaleAndTranslate(scale, tx, ty);
  }

  // ── Layout constants ───────────────────────────────────────
  // Boxes are as wide as their text and the gaps small, so that the whole
  // diagram fitted to the panel keeps its text large.
  var FONT_SIZE = 15;
  var LINE_H = 22;
  var HEAD_H = 24;
  var PAD = 10;
  var SIDE_GAP = 28;
  var OVERLAP_GAP = 10;

  // ── Style helpers ──────────────────────────────────────────
  function makeStyle(fill, stroke, extra) {
    var base = {
      shape: 'rectangle', rounded: true,
      fillColor: fill, strokeColor: stroke,
      fontColor: colours().text, fontSize: FONT_SIZE,
      fontFamily: 'Inter, sans-serif',
      whiteSpace: 'wrap', overflow: 'hidden',
      autoSize: false, resizable: false,
      align: 'left', verticalAlign: 'middle',
      spacingLeft: PAD, spacingRight: PAD,
      spacingTop: 6, spacingBottom: 6,
    };
    return Object.assign(base, extra || {});
  }

  function edgeStyle(dashed, noArrow, exitEntry) {
    var c = colours();
    var s = {
      strokeColor: c.edge, strokeWidth: 1.5,
      endArrow: noArrow ? 'none' : 'classic',
      endSize: noArrow ? 0 : 6,
      rounded: true,
      dashed: dashed ? true : false,
      dashPattern: dashed ? '5 3' : undefined,
    };
    if (exitEntry) Object.assign(s, exitEntry);
    return s;
  }

  function truncate(str, len) {
    return (!str) ? '' : (str.length > len ? str.substring(0, len - 1) + '\u2026' : str);
  }

  function escHtml(str) {
    return str.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  var ACRONYMS = { pdf: 'PDF', html: 'HTML', api: 'API', url: 'URL', tts: 'TTS', stt: 'STT', abc: 'ABC' };
  function titleCase(str) {
    return str.replace(/\b\w+/g, function (w) {
      var lower = w.toLowerCase();
      return ACRONYMS[lower] || (w.charAt(0).toUpperCase() + w.slice(1));
    });
  }

  // ── The settings as they stand ───────────────────────────────

  // The settings the diagram shows; a change of one draws it again.
  var SHOWN_SETTINGS = ['behavior', 'reasoning-effort', 'show-thinking'];

  // The way the AI works with the user (the Behavior select): its name, and
  // whether the app always works in it. Null where there is no select, and
  // in a chat that hides words, which has no work screen to write on.
  function currentBehavior() {
    var select = $id('behavior');
    if (!select || document.body.classList.contains('chat-tainted')) return null;
    var names = { iteration: 'Iteration', accumulation: 'Accumulation', facilitation: 'Facilitation' };
    return { value: select.value, name: names[select.value] || 'None', fixed: select.disabled };
  }

  // What the model is asked for beside its name: how much it reasons, where
  // it can be chosen, and whether its thinking is shown.
  function currentReasoning() {
    var lines = [];
    var effort = $id('reasoning-effort');
    if (effort && !effort.disabled && effort.value) lines.push('reasoning: ' + escHtml(effort.value));
    var thinking = $id('show-thinking');
    if (thinking && !thinking.disabled) lines.push('thinking: ' + (thinking.checked ? 'shown' : 'hidden'));
    return lines;
  }

  // Whether the user has added a text of their own to the system prompt.
  function hasAdditionalPrompt() {
    return !!(window.OwnInstructions && window.OwnInstructions.value().trim());
  }

  /**
   * Build an HTML label for a node.
   * opts: expandable, collapsible, separator, noBullets, scrollText, scrollHeight
   */
  function label(heading, bodyLines, opts) {
    opts = opts || {};
    var c = colours();
    var sub = opts.subColor || c.textSub;

    // Heading with expand/collapse indicator
    var headHtml = heading || '';
    if (opts.expandable) headHtml = '<span style="opacity:0.4">\u25b8</span> ' + headHtml;
    else if (opts.collapsible) headHtml = '<span style="opacity:0.4">\u25be</span> ' + headHtml;

    var html = '<div style="line-height:' + HEAD_H + 'px"><b>' + headHtml + '</b></div>';

    // Scrollable text area (System Prompt expanded)
    if (opts.scrollText) {
      html += '<div style="border-top:1px solid rgba(128,128,128,0.3);margin-top:2px;padding-top:4px">';
      html += '<div class="wv-scroll-text" style="max-height:' + (opts.scrollHeight || 120) + 'px;' +
              'color:' + sub + ';font-size:' + FONT_SIZE + 'px;' +
              'pointer-events:auto">' + escHtml(opts.scrollText) + '</div>';
      html += '</div>';
      return html;
    }

    // Regular body lines
    if (bodyLines && bodyLines.length > 0) {
      var useBullets = !opts.noBullets;
      var bodyHtml = bodyLines.map(function (l) {
        var prefix = useBullets ? '\u2022 ' : '';
        return '<div style="line-height:' + LINE_H + 'px;font-weight:normal;color:' + sub + '">' + prefix + l + '</div>';
      }).join('');

      if (opts.separator) {
        html += '<div style="border-top:1px solid rgba(128,128,128,0.3);margin-top:2px;padding-top:4px">' + bodyHtml + '</div>';
      } else {
        html += '<div style="margin-top:4px">' + bodyHtml + '</div>';
      }
    }

    return html;
  }

  // The width of a label as the browser draws it (the same font and size),
  // measured off screen; 0 where nothing is drawn.
  var measureEl = null;
  function labelWidth(html) {
    if (!measureEl) {
      measureEl = document.createElement('div');
      measureEl.style.cssText = 'position:absolute;left:-10000px;top:0;visibility:hidden;white-space:nowrap;' +
        'font-family:Inter, sans-serif;font-size:' + FONT_SIZE + 'px';
      document.body.appendChild(measureEl);
    }
    measureEl.innerHTML = html;
    return measureEl.scrollWidth || 0;
  }

  function calcSize(bodyCount, minW, opts) {
    opts = opts || {};
    var h = HEAD_H;
    if (opts.scrollArea) {
      h += 22 + opts.scrollArea;
    } else if (bodyCount > 0) {
      h += 6 + bodyCount * LINE_H;
    }
    return { w: minW || 180, h: h + PAD * 2 };
  }

  // ── Overlap resolution ──────────────────────────────────────

  /**
   * After side nodes have been positioned, detect and resolve node
   * overlaps. Only side nodes are moved; flow nodes stay fixed.
   */
  function resolveOverlaps(cellMap, graphData) {
    var flowSet = {};
    graphData.nodes.forEach(function (n) { if (n.flow) flowSet[n.id] = true; });

    var cells = [];
    graphData.nodes.forEach(function (n) {
      var c = cellMap[n.id];
      if (!c || !c.geometry) return;
      cells.push({ id: n.id, geo: c.geometry, movable: !flowSet[n.id] });
    });

    for (var iter = 0; iter < 10; iter++) {
      var moved = false;
      cells.sort(function (a, b) { return a.geo.y - b.geo.y; });

      for (var i = 0; i < cells.length; i++) {
        for (var j = i + 1; j < cells.length; j++) {
          var a = cells[i], b = cells[j];
          if (!b.movable) continue;
          // Must overlap horizontally
          if (a.geo.x + a.geo.width <= b.geo.x || b.geo.x + b.geo.width <= a.geo.x) continue;
          // Check vertical overlap
          var needed = a.geo.y + a.geo.height + OVERLAP_GAP;
          if (needed > b.geo.y) {
            b.geo.y = needed;
            moved = true;
          }
        }
      }
      if (!moved) break;
    }
  }

  // ── Graph data adapter ───────────────────────────────────────

  function buildGraphData(data, expanded) {
    expanded = expanded || new Set();
    var nodes = [];
    var flowEdges = [];
    var sideEdges = [];
    var id = 0;
    var nid = function () { return 'n' + (++id); };

    // Runtime state (user's current settings panel) — drives conditional
    // STT/TTS nodes and the "Expressive Speech" feature entry.
    var params = (typeof window !== 'undefined' && window.params) || {};
    var autoSpeechOn = params.auto_speech === true || params.auto_speech === 'true';
    var ttsProvider = params.tts_provider || '';
    var sttModel = params.stt_model || '';
    var ttsVoice = params.tts_voice || params.elevenlabs_tts_voice ||
                   params.gemini_tts_voice || params.grok_tts_voice ||
                   params.mistral_tts_voice || '';

    // 0. Speech Input (STT) — only when Auto Speech is on
    var sttId = null;
    if (autoSpeechOn) {
      sttId = nid();
      var sttBody = sttModel ? [sttModel] : [];
      nodes.push({ id: sttId, type: 'speech', heading: 'Speech Input (STT)', body: sttBody, flow: true });
    }

    // 1. User Input
    var inputId = nid();
    var inputTypes = data.input_types || ['text'];
    var inputBody = (inputTypes.length > 1) ? inputTypes.map(function (t) { return titleCase(t); }) : [];
    nodes.push({ id: inputId, type: 'input', heading: 'User Input', body: inputBody, flow: true });
    if (sttId) flowEdges.push({ from: sttId, to: inputId });

    // 2. System Prompt — expandable (scrollable when expanded)
    var promptId = nid();
    var promptExp = expanded.has('prompt');
    additionalShown = hasAdditionalPrompt();
    nodes.push({
      id: promptId, type: 'prompt', heading: 'System Prompt',
      body: additionalShown ? ['App', 'Additional system prompt'] : [], flow: true,
      promptText: promptExp ? (data.system_prompt || null) : null,
      expandKey: promptExp ? null : 'prompt',
      collapseKey: promptExp ? 'prompt' : null,
      tooltip: promptExp ? 'Click to collapse' : 'Click to show excerpt'
    });
    flowEdges.push({ from: inputId, to: promptId });

    // The behavior — side node of System Prompt: it adds its instructions
    // there, and has the AI write the document on the work screen.
    var behavior = currentBehavior();
    if (behavior) {
      var bId = nid();
      nodes.push({
        id: bId, type: 'behavior', heading: 'Behavior: ' + behavior.name,
        body: [behavior.fixed ? 'fixed by the app' : 'can be chosen']
          .concat(behavior.value ? ['writes with: Write Section'] : []),
        flow: false, sideOf: promptId, side: 'left'
      });
      sideEdges.push({ from: promptId, to: bId, dashed: true, noArrow: true, direction: 'left' });
    }

    // 3. Model — expandable
    // The model chosen in the settings, where it is one of the app's.
    var models = data.models || [];
    var modelLabel = (params.model && models.indexOf(params.model) >= 0) ? params.model : (models[0] || 'model');
    var modelId = nid();
    var core = data.core || {};
    var modelExp = expanded.has('model');
    var modelBody = currentReasoning();
    if (modelExp) {
      if (data.provider) modelBody.push('provider: ' + data.provider);
      if ((data.models || []).length > 1) modelBody.push('models: ' + data.models.join(', '));
      if (core.temperature != null) modelBody.push('temperature: ' + core.temperature);
      if (core.context_size) modelBody.push('context: ' + core.context_size + ' msgs');
      if (core.max_tokens) modelBody.push('max tokens: ' + core.max_tokens);
    }
    nodes.push({
      id: modelId, type: 'model', heading: truncate(modelLabel, 28), body: modelBody, flow: true,
      expandKey: modelExp ? null : 'model',
      collapseKey: modelExp ? 'model' : null,
      tooltip: modelExp ? 'Click to collapse' : 'Click to show parameters'
    });
    flowEdges.push({ from: promptId, to: modelId });

    // 4. Response
    var responseId = nid();
    var outTypes = data.output_types || [];
    var responseBody = outTypes.map(function (t) { return titleCase(t + ' output'); });
    nodes.push({ id: responseId, type: 'response', heading: 'Response', body: responseBody, flow: true });
    flowEdges.push({ from: modelId, to: responseId });

    // 5. Speech Output (TTS) — only when Auto Speech is on
    var ttsId = null;
    if (autoSpeechOn) {
      ttsId = nid();
      var ttsBody = [];
      if (ttsProvider) ttsBody.push(ttsProvider);
      if (ttsVoice) ttsBody.push('voice: ' + ttsVoice);
      nodes.push({ id: ttsId, type: 'speech', heading: 'Speech Output (TTS)', body: ttsBody, flow: true });
      flowEdges.push({ from: responseId, to: ttsId });
    }

    // ── Tools — side node of Model ──────────────────────────────
    // The tool a behavior writes with is there only while one is chosen.
    var writes = !!(behavior && behavior.value);
    var tools = (data.tools || []).filter(function (t) { return writes || t.name !== 'write_section'; });
    var sharedGroups = (data.shared_tool_groups || []).filter(function (g) { return writes || g.name !== 'documents'; });
    var hasTools = tools.length > 0 || sharedGroups.length > 0;

    if (hasTools) {
      var grouped = new Set();
      sharedGroups.forEach(function (g) { (g.tool_names || []).forEach(function (n) { grouped.add(n); }); });
      var inlineTools = tools.filter(function (t) { return !grouped.has(t.name); });

      // Tools the session unlocked dynamically via request_tool (progressive
      // tool disclosure). Conditional groups flip \uD83D\uDD12 \u2192 \uD83D\udd13 once any of their
      // tools is unlocked, and unlocked tool names get a \u2713 so the chart
      // reflects the session's actual (widened) capability set.
      var unlockedSet = new Set(data.unlocked_tools || []);

      // One box per visibility: the tools the model always has, and the
      // ones it asks for. Each starts closed, as a count of its tools.
      [['always', 'Tools (Always)'], ['conditional', 'Tools (Conditional)']].forEach(function (kind) {
        var visibility = kind[0], heading = kind[1];
        var conditional = visibility === 'conditional';
        var groups = sharedGroups.filter(function (g) { return (g.visibility === 'conditional') === conditional; });
        var singles = inlineTools.filter(function (t) { return (t.visibility === 'conditional') === conditional; });
        if (groups.length === 0 && singles.length === 0) return;

        var toolNames = singles.map(function (t) { return t.name; });
        groups.forEach(function (g) { toolNames = toolNames.concat(g.tool_names || []); });
        var boxKey = 'tools:' + visibility;
        var open = expanded.has(boxKey);

        var toolBody = [];
        if (open) {
          groups.forEach(function (g) {
            var names = g.tool_names || [];
            var isExp = expanded.has('tg:' + g.name);
            var arrow = (names.length > 0) ? (isExp ? '\u25be ' : '\u25b8 ') : '';
            var gLock = names.some(function (n) { return unlockedSet.has(n); }) ? '\uD83D\udd13 ' : '';
            toolBody.push(arrow + gLock + titleCase(g.name.replace(/_/g, ' ')) + ' (' + names.length + ')');
            if (isExp) names.forEach(function (n) { toolBody.push('\u00a0\u00a0\u00a0\u00a0<span data-tool="' + escHtml(n) + '">' + titleCase(n.replace(/_/g, ' ')) + (unlockedSet.has(n) ? ' \u2713' : '') + '</span>'); });
          });
          singles.forEach(function (t) {
            toolBody.push('<span data-tool="' + escHtml(t.name) + '">' + titleCase(t.name.replace(/_/g, ' ')) + '</span>');
          });
        }

        var toolId = nid();
        nodes.push({
          id: toolId, type: 'toolGroup', heading: heading + ' \u00b7 ' + toolNames.length, body: toolBody,
          flow: false, sideOf: modelId, side: 'right',
          isToolContainer: true, toolBox: boxKey, toolGroups: groups, toolNames: toolNames,
          expandKey: open ? null : boxKey,
          tooltip: open ? 'Click the heading to close, a group to expand/collapse' : 'Click to list the tools'
        });
        sideEdges.push({ from: modelId, to: toolId, dashed: true, direction: 'right' });
      });
    }

    // ── Agents — side nodes of Model ────────────────────────────
    var agents = data.agents || {};
    Object.keys(agents).forEach(function (name) {
      var aId = nid();
      var ak = 'agent:' + name;
      var aExp = expanded.has(ak);
      var aBody = aExp ? ['model: ' + agents[name]] : [];
      nodes.push({
        id: aId, type: 'agent', heading: titleCase(name.replace(/_/g, ' ')), body: aBody,
        flow: false, sideOf: modelId, side: 'right',
        expandKey: aExp ? null : ak, collapseKey: aExp ? ak : null,
        tooltip: aExp ? 'Click to collapse' : 'Click to show details'
      });
      sideEdges.push({ from: modelId, to: aId, dashed: true, direction: 'right' });
    });

    // ── Features — side node of Model (right) ─────────────────
    var features = data.features || {};
    var onFeatures = Object.keys(features).filter(function (f) { return features[f]; });
    // Expressive Speech is a runtime-activated feature (auto_speech on +
    // TTS family with marker vocabulary or out-of-band instructions). We
    // add it to the features list when currently active so users can see
    // it applies to this conversation. See docs_dev/expressive_speech.md.
    if (autoSpeechOn && typeof window !== 'undefined' && window.TtsTagSanitizer) {
      var fam = window.TtsTagSanitizer.familyFor(ttsProvider);
      var expressiveActive = window.TtsTagSanitizer.tagAware(ttsProvider) ||
                             fam === 'openai-instruction';
      if (expressiveActive && onFeatures.indexOf('expressive_speech') < 0) {
        onFeatures.push('expressive_speech');
      }
    }
    if (onFeatures.length > 0) {
      var fId = nid();
      nodes.push({
        id: fId, type: 'feature', heading: 'Features',
        body: onFeatures.map(function (f) { return titleCase(f.replace(/_/g, ' ')); }),
        flow: false, sideOf: modelId, side: 'left'
      });
      sideEdges.push({ from: modelId, to: fId, dashed: true, noArrow: true, direction: 'left' });
    }

    // ── Message History — always shown, left of Response ─────────
    var hId = nid();
    nodes.push({
      id: hId, type: 'history', heading: 'Message History',
      body: [],
      flow: false, sideOf: responseId, side: 'left'
    });
    sideEdges.push({ from: responseId, to: hId, dashed: true, noArrow: true, direction: 'left' });

    var feedbackEdges = [{ from: hId, to: inputId }];

    return {
      nodes: nodes, flowEdges: flowEdges, sideEdges: sideEdges,
      feedbackEdges: feedbackEdges
    };
  }

  // ── Node styles ──────────────────────────────────────────────

  function getNodeStyle(type) {
    var c = colours();
    switch (type) {
    case 'input': case 'response':
      return makeStyle(c.input, c.inputBdr, { arcSize: 40 });
    case 'speech':
      return makeStyle(c.speech, c.speechBdr, { arcSize: 40 });
    case 'prompt': case 'behavior':
      return makeStyle(c.prompt, c.promptBdr, { rounded: false });
    case 'model':
      return makeStyle(c.model, c.modelBdr);
    case 'toolGroup':
      return makeStyle(c.toolGroup, c.toolBdr, { strokeWidth: 1.5 });
    case 'agent':
      return makeStyle(c.agent, c.agentBdr, { strokeWidth: 1.5 });
    case 'feature':
      return makeStyle(c.feature, c.featureBdr);
    case 'history':
      return makeStyle(c.history, c.historyBdr);
    default:
      return makeStyle(c.feature, c.featureBdr);
    }
  }

  // ── Rendering ────────────────────────────────────────────────

  function renderGraph(graphData, skipFit) {
    if (!graph) return;
    var parent = graph.getDefaultParent();
    var cellMap = {};
    var sideNodes = [];
    toolCells = [];

    // Step 1: insert all nodes + flow edges.
    graph.batchUpdate(function () {
      graphData.nodes.forEach(function (n) {
        var bodyCount = n.body ? n.body.length : 0;
        var isExpanded = !!n.collapseKey;
        var hasScrollText = !!n.promptText;
        var isSideWithBody = !n.flow && bodyCount > 0;

        // Build label
        var lbl;
        if (hasScrollText) {
          lbl = label(n.heading, null, {
            collapsible: true, scrollText: n.promptText, scrollHeight: 120
          });
        } else {
          lbl = label(n.heading, n.body, {
            expandable: !!n.expandKey, collapsible: !!n.collapseKey,
            subColor: colours().textSub,
            separator: (isExpanded && bodyCount > 0) || isSideWithBody,
            noBullets: n.isToolContainer
          });
        }

        // Determine width: the text's, within a smallest width per kind
        var minW;
        if (hasScrollText) minW = 320;
        else if (n.isToolContainer) minW = 160;
        else if (n.type === 'feature' || n.type === 'history' || n.type === 'behavior') minW = 140;
        else minW = 150;
        if (!hasScrollText) minW = Math.max(minW, labelWidth(lbl) + PAD * 2 + 4);

        // Determine size
        var size;
        if (hasScrollText) {
          size = calcSize(0, minW, { scrollArea: 120 });
        } else {
          size = calcSize(bodyCount, minW);
        }

        var cell = graph.insertVertex(parent, n.id, lbl, 0, 0, size.w, size.h, getNodeStyle(n.type));
        if (n.tooltip) cell.tooltip = n.tooltip;
        if (n.expandKey) cell.expandKey = n.expandKey;
        if (n.collapseKey) cell.collapseKey = n.collapseKey;
        if (n.isToolContainer) {
          cell.isToolContainer = true;
          cell.toolBox = n.toolBox;
          cell.toolGroups = n.toolGroups;
          cell.toolNames = n.toolNames;
          cell.toolHeading = n.heading;
          toolCells.push(cell);
        }
        cell.nodeType = n.type;
        cellsByType[n.type] = cell;
        cellMap[n.id] = cell;

        if (!n.flow) {
          cell._sideOf = n.sideOf;
          sideNodes.push({ id: n.id, sideOf: n.sideOf, side: n.side || 'right' });
        }
      });

      graphData.flowEdges.forEach(function (e) {
        var src = cellMap[e.from], tgt = cellMap[e.to];
        if (src && tgt) {
          var edgeCell = graph.insertEdge(parent, null, '', src, tgt, edgeStyle(e.dashed, e.noArrow));
          edgesByKey[src.id + '\u2192' + tgt.id] = edgeCell;
        }
      });
    });

    // The flow column's boxes take one width: the widest of them.
    var flowCells = graphData.nodes.filter(function (n) { return n.flow; })
      .map(function (n) { return cellMap[n.id]; })
      .filter(function (c) { return c && c.geometry; });
    var flowW = flowCells.reduce(function (w, c) { return Math.max(w, c.geometry.width); }, 0);
    flowCells.forEach(function (c) { c.geometry.width = flowW; });

    // Step 2: hierarchical layout on flow nodes only.
    // Hide side nodes so the layout engine ignores them.
    sideNodes.forEach(function (sn) {
      var c = cellMap[sn.id];
      if (c) c.setVisible(false);
    });

    var layout = new HierarchicalLayout(graph);
    layout.orientation = 'north';
    layout.intraCellSpacing = 18;
    layout.interRankCellSpacing = 22;
    layout.interHierarchySpacing = 18;
    layout.disableEdgeStyle = false;
    layout.execute(parent);

    // Step 3: position side nodes on left/right, center-aligned with parent.
    graph.batchUpdate(function () {
      var leftSide = [], rightSide = [];
      sideNodes.forEach(function (sn) {
        if (sn.side === 'left') leftSide.push(sn);
        else rightSide.push(sn);
      });

      // Helper: position a column of side nodes
      function positionColumn(nodes, direction) {
        if (nodes.length === 0) return;
        var byParent = {};
        nodes.forEach(function (sn) {
          if (!byParent[sn.sideOf]) byParent[sn.sideOf] = [];
          byParent[sn.sideOf].push(sn.id);
        });

        var pids = Object.keys(byParent).sort(function (a, b) {
          var ya = cellMap[a] && cellMap[a].geometry ? cellMap[a].geometry.y : 0;
          var yb = cellMap[b] && cellMap[b].geometry ? cellMap[b].geometry.y : 0;
          return ya - yb;
        });

        // For right column: consistent X from max right-edge of parents
        var colX;
        if (direction === 'right') {
          colX = 0;
          pids.forEach(function (pid) {
            var pc = cellMap[pid];
            if (pc && pc.geometry) {
              var re = pc.geometry.x + pc.geometry.width + SIDE_GAP;
              if (re > colX) colX = re;
            }
          });
        }

        var nextY = -Infinity;
        pids.forEach(function (parentId) {
          var pc = cellMap[parentId];
          if (!pc || !pc.geometry) return;
          var pg = pc.geometry;

          // Center-align first side node with parent
          var firstId = byParent[parentId][0];
          var firstCell = cellMap[firstId];
          var firstH = (firstCell && firstCell.geometry) ? firstCell.geometry.height : 0;
          var idealY = pg.y + pg.height / 2 - firstH / 2;
          var yOff = Math.max(idealY, nextY);

          byParent[parentId].forEach(function (sideId) {
            var sc = cellMap[sideId];
            if (!sc || !sc.geometry) return;
            sc.setVisible(true);
            var sg = sc.geometry;
            sg.x = (direction === 'right') ? colX : pg.x - sg.width - SIDE_GAP;
            sg.y = yOff;
            yOff += sg.height + OVERLAP_GAP;
          });
          nextY = yOff;
        });
      }

      positionColumn(rightSide, 'right');
      positionColumn(leftSide, 'left');
      resolveOverlaps(cellMap, graphData);

      // Add side edges with horizontal exit/entry constraints
      graphData.sideEdges.forEach(function (e) {
        var src = cellMap[e.from], tgt = cellMap[e.to];
        if (!src || !tgt || !src.geometry || !tgt.geometry) return;

        var srcG = src.geometry, tgtG = tgt.geometry;
        var tgtCenterY = tgtG.y + tgtG.height / 2;
        var srcRelY = (tgtCenterY - srcG.y) / srcG.height;
        var canHorizontal = srcRelY >= 0.05 && srcRelY <= 0.95;

        var ee;
        if (e.direction === 'right') {
          if (canHorizontal) {
            ee = { exitX: 1, exitY: srcRelY, entryX: 0, entryY: 0.5 };
          } else {
            ee = { exitX: 1, exitY: Math.max(0.05, Math.min(0.95, srcRelY)), entryX: 0, entryY: 0.5 };
          }
        } else if (e.direction === 'left') {
          if (canHorizontal) {
            ee = { exitX: 0, exitY: srcRelY, entryX: 1, entryY: 0.5 };
          } else {
            ee = { exitX: 0, exitY: Math.max(0.05, Math.min(0.95, srcRelY)), entryX: 1, entryY: 0.5 };
          }
        }

        var edge = graph.insertEdge(parent, null, '', src, tgt, edgeStyle(e.dashed, e.noArrow, ee));
        edgesByKey[src.id + '\u2192' + tgt.id] = edge;

        // Add elbow waypoint when edge can't be perfectly horizontal
        if (!canHorizontal && edge.geometry && ee) {
          var exitAbsY = srcG.y + Math.max(0.05, Math.min(0.95, srcRelY)) * srcG.height;
          var midX = (e.direction === 'right')
            ? (srcG.x + srcG.width + tgtG.x) / 2
            : (tgtG.x + tgtG.width + srcG.x) / 2;
          edge.geometry.points = [
            new Point(midX, exitAbsY),
            new Point(midX, tgtCenterY)
          ];
        }
      });

      // Feedback edges: History/Context → User Input (orthogonal L-shaped routes)
      if (graphData.feedbackEdges) {
        graphData.feedbackEdges.forEach(function (fe, idx) {
          var fromCell = cellMap[fe.from], inputCell = cellMap[fe.to];
          if (fromCell && inputCell && fromCell.geometry && inputCell.geometry) {
            var fg = fromCell.geometry, ig = inputCell.geometry;
            // The line goes up left of every box beside its way, so it
            // crosses none.
            var top = Math.min(fg.y, ig.y), bottom = Math.max(fg.y + fg.height, ig.y + ig.height);
            var leftEdge = Object.keys(cellMap).reduce(function (x, id) {
              var g = cellMap[id].geometry;
              if (!g || g.y > bottom || g.y + g.height < top) return x;
              return Math.min(x, g.x);
            }, Math.min(fg.x, ig.x));
            var leftX = leftEdge - 20 - idx * 16;
            var fbStyle = edgeStyle(true, false, {
              exitX: 0, exitY: 0.5,
              entryX: 0, entryY: 0.5
            });
            var fbEdge = graph.insertEdge(parent, null, '', fromCell, inputCell, fbStyle);
            if (fbEdge.geometry) {
              fbEdge.geometry.points = [
                new Point(leftX, fg.y + fg.height / 2),
                new Point(leftX, ig.y + ig.height / 2)
              ];
            }
          }
        });
      }
    });

    setupScrollAreas();
    if (!skipFit) fitGraphToContainer();
  }

  /** Enable scrolling inside prompt scroll areas without triggering graph pan */
  function setupScrollAreas() {
    if (!container) return;
    var areas = container.querySelectorAll('.wv-scroll-text');
    areas.forEach(function (el) {
      el.addEventListener('wheel', function (e) { e.stopPropagation(); }, { passive: true });
      el.addEventListener('pointerdown', function (e) { e.stopPropagation(); });
    });
  }

  // The scale at which the diagram's text is as large as the page's: a small
  // diagram fitted to the panel grows no larger than that.
  function pageTextScale() {
    var bodyPx = parseFloat(window.getComputedStyle(document.body).fontSize) || 14;
    return bodyPx / FONT_SIZE;
  }

  // Shows the whole diagram in the panel.
  function fitGraphToContainer() {
    if (!graph || !container) return;
    var view = graph.getView();
    view.scaleAndTranslate(1, 0, 0);
    var bounds = graph.getGraphBounds();
    if (!bounds || bounds.width === 0 || bounds.height === 0) return;
    var cw = container.clientWidth, ch = container.clientHeight;
    if (cw === 0 || ch === 0) return;
    var pad = 12;
    var sx = (cw - pad * 2) / bounds.width;
    var sy = (ch - pad * 2) / bounds.height;
    placeGraph(Math.max(Math.min(sx, sy, pageTextScale()), 0.15));
  }

  // ── Click handling ───────────────────────────────────────────

  function setupClickHandler() {
    if (!container) return;
    var downPos = null;
    container.addEventListener('pointerdown', function (e) {
      // Don't track clicks inside scroll areas (let them scroll)
      if (e.target.closest && e.target.closest('.wv-scroll-text')) return;
      downPos = { x: e.clientX, y: e.clientY };
    }, true);
    container.addEventListener('pointerup', function (evt) {
      if (!downPos || !graph) { downPos = null; return; }
      var dx = evt.clientX - downPos.x, dy = evt.clientY - downPos.y;
      downPos = null;
      if (Math.abs(dx) > 5 || Math.abs(dy) > 5) return;
      var rect = container.getBoundingClientRect();
      var x = evt.clientX - rect.left, y = evt.clientY - rect.top;
      var cell = graph.getCellAt(x, y);
      if (!cell) return;
      if (cell.isToolContainer && !cell.expandKey) { handleToolClick(cell, x, y); return; }
      if (cell.expandKey) toggleGroup(cell.expandKey);
      else if (cell.collapseKey) toggleGroup(cell.collapseKey);
    }, true);
  }

  function handleToolClick(cell, x, y) {
    var view = graph.getView();
    var scale = view.scale || 1;
    var cellScreenY;
    var state = view.getState(cell);
    if (state) {
      cellScreenY = state.y;
    } else if (cell.geometry) {
      var vty = view.translate ? view.translate.y : 0;
      cellScreenY = (cell.geometry.y + vty) * scale;
    } else {
      return;
    }
    // spacingTop(6) + header(HEAD_H) + separator(margin:2 + border:1 + padding:4 = 7)
    var bodyTop = (6 + HEAD_H + 7) * scale;
    var lineH = LINE_H * scale;
    var localY = y - cellScreenY - bodyTop;
    if (localY < 0) { toggleGroup(cell.toolBox); return; }
    var idx = Math.floor(localY / lineH);

    var groups = cell.toolGroups || [];
    var exp = getExpanded();
    var cur = 0;
    for (var i = 0; i < groups.length; i++) {
      var g = groups[i], names = g.tool_names || [], gk = 'tg:' + g.name;
      var isExp = exp.has(gk);
      if (idx === cur && names.length > 0) { toggleGroup(gk); return; }
      cur += 1;
      if (isExp) {
        if (idx < cur + names.length) { toggleGroup(gk); return; }
        cur += names.length;
      }
    }
  }

  // ── Tooltip ──────────────────────────────────────────────────

  function setupTooltips() {
    if (!container) return;
    container.addEventListener('mousemove', function (evt) {
      if (!graph) return;
      var rect = container.getBoundingClientRect();
      var cell = graph.getCellAt(evt.clientX - rect.left, evt.clientY - rect.top);
      container.style.cursor = (cell && (cell.expandKey || cell.collapseKey || cell.isToolContainer)) ? 'pointer' : '';
      if (cell && cell.tooltip) showTooltip(evt.clientX, evt.clientY, cell.tooltip);
      else hideTooltip();
    });
    container.addEventListener('mouseleave', function () { hideTooltip(); container.style.cursor = ''; });
  }
  function showTooltip(x, y, text) {
    if (!tooltip) { tooltip = document.createElement('div'); tooltip.className = 'wv-tooltip'; document.body.appendChild(tooltip); }
    tooltip.textContent = text; tooltip.style.display = 'block';
    tooltip.style.left = (x + 12) + 'px'; tooltip.style.top = (y + 12) + 'px';
  }
  function hideTooltip() { if (tooltip) tooltip.style.display = 'none'; }

  // ── Panel title ──────────────────────────────────────────────

  function updateTitle(name) {
    var el = $id('workflowViewerLabel');
    if (!el) return;
    var base = 'Workflow Viewer';
    if (typeof i18next !== 'undefined' && i18next.t) {
      var t = i18next.t('ui.workflowViewer');
      if (t && t !== 'ui.workflowViewer') base = t;
    }
    el.innerHTML = '<i class="fas fa-project-diagram me-1"></i> ' + base + (name ? ' \u2014 ' + name : '');
  }

  function buildLegend() {
    if (!panelEl) return;
    var el = panelEl.querySelector('.workflow-viewer-legend');
    if (!el) return;
    el.innerHTML = '';
    LEGEND.forEach(function (i) {
      var s = document.createElement('span'); s.className = 'wv-legend-item';
      s.innerHTML = '<span class="wv-legend-swatch" style="background:' + i.colour + '"></span>' + i.label;
      el.appendChild(s);
    });
  }

  // ── Graph creation ─────────────────────────────────────────

  function createGraph() {
    if (graph) { graph.destroy(); graph = null; }
    graph = new Graph(container);
    graph.setHtmlLabels(true);
    graph.setCellsMovable(false); graph.setCellsResizable(false);
    graph.setCellsEditable(false); graph.setCellsCloneable(false);
    graph.setCellsDeletable(false); graph.setCellsDisconnectable(false);
    graph.setConnectable(false); graph.setCellsSelectable(false);
    graph.setAutoSizeCells(true); graph.setPanning(true);
    var h = graph.getPlugin('PanningHandler');
    if (h) { h.useLeftButtonForPanning = true; h.ignoreCell = true; }
    return graph;
  }

  // ── Floating panel: drag, resize, persistence ──────────────

  var MIN_PANEL_W = 320;
  var MIN_PANEL_H = 200;
  var DEFAULT_W = 520;
  var DEFAULT_H = 380;
  var RESIZE_ZONE = 6;
  var STORAGE_KEY = 'wv-panel-rect';
  var MODE_STORAGE_KEY = 'wv-display-mode';
  var BEFORE_FLOATING_KEY = 'wv-mode-before-floating';

  var panelRect = null;          // { left, top, width, height }
  var currentMode = 'hidden';    // 'hidden' | 'inline' | 'floating'
  var modeBeforeFloating = null; // 'hidden' | 'inline' — what to restore on X close from floating
  var isDragging = false;
  var isResizing = false;
  var resizeDir = '';             // 'n','s','e','w','ne','nw','se','sw'
  var dragStart = { x: 0, y: 0 };
  var rectStart = null;

  var CURSOR_MAP = {
    n: 'ns-resize', s: 'ns-resize', e: 'ew-resize', w: 'ew-resize',
    ne: 'nesw-resize', sw: 'nesw-resize', nw: 'nwse-resize', se: 'nwse-resize'
  };

  function savePanelRect() {
    if (!panelRect) return;
    try { localStorage.setItem(STORAGE_KEY, JSON.stringify(panelRect)); } catch (e) { /* ignore */ }
  }

  function loadPanelRect() {
    try {
      var s = localStorage.getItem(STORAGE_KEY);
      if (s) return JSON.parse(s);
    } catch (e) { /* ignore */ }
    return null;
  }

  function loadDisplayMode() {
    try {
      var m = localStorage.getItem(MODE_STORAGE_KEY);
      if (m === 'hidden' || m === 'inline' || m === 'floating') return m;
    } catch (e) { /* ignore */ }
    return 'inline';
  }

  function saveDisplayMode(mode) {
    try { localStorage.setItem(MODE_STORAGE_KEY, mode); } catch (e) { /* ignore */ }
  }

  function loadModeBeforeFloating() {
    try {
      var m = localStorage.getItem(BEFORE_FLOATING_KEY);
      if (m === 'hidden' || m === 'inline') return m;
    } catch (e) { /* ignore */ }
    return null;
  }

  function saveModeBeforeFloating(mode) {
    try {
      if (mode) localStorage.setItem(BEFORE_FLOATING_KEY, mode);
      else localStorage.removeItem(BEFORE_FLOATING_KEY);
    } catch (e) { /* ignore */ }
  }

  function updateSegmentControl(mode) {
    ['hidden', 'inline', 'floating'].forEach(function (m) {
      var btn = $id('wv-mode-' + m);
      if (!btn) return;
      btn.classList.toggle('active', m === mode);
      btn.setAttribute('aria-pressed', String(m === mode));
    });
  }

  // ── Inline-mode height helpers ───────────────────────────────
  // Inline mode is as tall as the diagram needs at the size it is shown
  // (its text no larger than the page's), within the viewport height that
  // still leaves the Start Session button visible. The user can override
  // with a vertical drag on the corner grip; that override is persisted.

  var INLINE_HEIGHT_KEY = 'wv-inline-height';

  function loadInlineHeight() {
    try {
      var s = localStorage.getItem(INLINE_HEIGHT_KEY);
      if (s) {
        var n = parseInt(s, 10);
        if (!isNaN(n) && n > 0) return n;
      }
    } catch (e) { /* ignore */ }
    return null;
  }

  function saveInlineHeight(h) {
    try { localStorage.setItem(INLINE_HEIGHT_KEY, String(Math.round(h))); } catch (e) { /* ignore */ }
  }

  function computeInlineHeight() {
    var host = $id('workflow-viewer-inline-host');
    if (!host) return DEFAULT_H;
    var hostRect = host.getBoundingClientRect();
    // Reserve space below the panel for the Start Session button + margins.
    // We use the button's own offsetHeight (constant) plus fixed gaps —
    // NOT its current top position — to avoid a circular dependency where
    // the panel's height pushes Start down, which we'd then read as more
    // available space, growing the panel on every recompute.
    var startActions = $id('config-actions');
    var startHeight = (startActions && startActions.offsetHeight > 0)
      ? startActions.offsetHeight
      : 48;
    var reservedBelow = startHeight + 32; // ~16px gap above + ~16px below
    var statusBar = $id('status-bar');
    var available = window.innerHeight - (statusBar ? statusBar.offsetHeight : 0) - hostRect.top - reservedBelow;
    return Math.max(MIN_PANEL_H, available);
  }

  // The height the panel needs to show the whole diagram as
  // fitGraphToContainer shows it at the panel's width: the diagram, its
  // margins, and the panel's header and legend. null before it is drawn.
  function contentHeight() {
    if (!graph || !container || !panelEl || container.clientWidth === 0) return null;
    var view = graph.getView();
    var scale = view.scale || 1;
    var bounds = graph.getGraphBounds();
    if (!bounds || bounds.width === 0 || bounds.height === 0) return null;
    var pad = 12;
    var shown = Math.min((container.clientWidth - pad * 2) / (bounds.width / scale), pageTextScale());
    var chrome = panelEl.getBoundingClientRect().height - container.clientHeight;
    return Math.ceil((bounds.height / scale) * shown + pad * 4 + chrome);
  }

  // The height the inline panel takes where it is now: what the user set,
  // or what the diagram needs, within what the viewport leaves above the
  // Start Session button.
  function inlineHeight() {
    var available = computeInlineHeight();
    var saved = loadInlineHeight();
    if (saved && saved > 0) return Math.min(saved, available);
    var needed = contentHeight();
    return needed ? Math.max(MIN_PANEL_H, Math.min(needed, available)) : available;
  }

  // True when the inline panel is shown at another height than its place
  // gives it now (it was sized while hidden, or where it stood before).
  function inlineHeightStale() {
    if (currentMode !== 'inline' || !panelEl || panelEl.offsetParent === null) return false;
    return Math.abs(panelEl.getBoundingClientRect().height - inlineHeight()) > 2;
  }

  function applyInlineHeight() {
    if (currentMode !== 'inline' || !panelEl) return;
    var h = inlineHeight();
    panelEl.style.height = h + 'px';
    panelEl.style.maxHeight = 'none';
    if (graph) {
      requestAnimationFrame(function () {
        graph.sizeDidChange();
        fitGraphToContainer();
      });
    }
  }

  function defaultRect() {
    var vw = window.innerWidth, vh = window.innerHeight;
    return {
      left: Math.max(20, vw - DEFAULT_W - 20),
      top: 60,
      width: Math.min(DEFAULT_W, vw - 40),
      height: Math.min(DEFAULT_H, vh - 80)
    };
  }

  function applyPanelRect(rect) {
    var vw = window.innerWidth, vh = window.innerHeight;
    // Clamp size
    rect.width = Math.max(MIN_PANEL_W, Math.min(rect.width, vw - 20));
    rect.height = Math.max(MIN_PANEL_H, Math.min(rect.height, vh - 20));
    // Clamp position (ensure at least 40px visible)
    rect.left = Math.max(-rect.width + 40, Math.min(rect.left, vw - 40));
    rect.top = Math.max(0, Math.min(rect.top, vh - 40));
    // Apply
    panelEl.style.left = rect.left + 'px';
    panelEl.style.top = rect.top + 'px';
    panelEl.style.width = rect.width + 'px';
    panelEl.style.height = rect.height + 'px';
    panelEl.style.right = 'auto';
    panelRect = rect;
  }

  function getCurrentRect() {
    if (!panelEl) return defaultRect();
    var r = panelEl.getBoundingClientRect();
    return { left: r.left, top: r.top, width: r.width, height: r.height };
  }

  // Detect which resize direction based on pointer position within panel
  function detectResizeDir(e) {
    if (!panelEl) return '';
    var r = panelEl.getBoundingClientRect();
    var x = e.clientX - r.left, y = e.clientY - r.top;
    var w = r.width, h = r.height;
    var top = y < RESIZE_ZONE, bot = y > h - RESIZE_ZONE;
    var left = x < RESIZE_ZONE, right = x > w - RESIZE_ZONE;
    if (top && left) return 'nw';
    if (top && right) return 'ne';
    if (bot && left) return 'sw';
    if (bot && right) return 'se';
    if (top) return 'n';
    if (bot) return 's';
    if (left) return 'w';
    if (right) return 'e';
    return '';
  }

  function setupDrag() {
    if (!panelEl) return;
    var headerEl = panelEl.querySelector('.wv-panel-header');
    if (!headerEl) return;

    headerEl.addEventListener('pointerdown', function (e) {
      if (currentMode !== 'floating') return;
      // Don't drag when clicking buttons in the header
      if (e.target.closest && e.target.closest('.wv-panel-controls')) return;
      if (e.button !== 0) return;
      e.preventDefault();
      headerEl.setPointerCapture(e.pointerId);
      isDragging = true;
      headerEl.classList.add('wv-dragging');
      dragStart = { x: e.clientX, y: e.clientY };
      rectStart = getCurrentRect();
    });

    headerEl.addEventListener('pointermove', function (e) {
      if (!isDragging || !rectStart) return;
      var dx = e.clientX - dragStart.x, dy = e.clientY - dragStart.y;
      var newRect = {
        left: rectStart.left + dx,
        top: rectStart.top + dy,
        width: rectStart.width,
        height: rectStart.height
      };
      applyPanelRect(newRect);
    });

    function stopDrag() {
      if (!isDragging) return;
      isDragging = false;
      headerEl.classList.remove('wv-dragging');
      savePanelRect();
    }
    headerEl.addEventListener('pointerup', stopDrag);
    headerEl.addEventListener('pointercancel', stopDrag);
    headerEl.addEventListener('lostpointercapture', stopDrag);
  }

  function setupResize() {
    if (!panelEl) return;

    // Update cursor on hover near edges (floating mode only)
    panelEl.addEventListener('pointermove', function (e) {
      if (currentMode !== 'floating') return;
      if (isDragging || isResizing) return;
      var dir = detectResizeDir(e);
      panelEl.style.cursor = dir ? CURSOR_MAP[dir] : '';
    });

    panelEl.addEventListener('pointerdown', function (e) {
      if (currentMode !== 'floating') return;
      if (isDragging) return;
      var dir = detectResizeDir(e);
      if (!dir) return;
      // Don't start resize from header area (let drag handle it)
      if (e.target.closest && e.target.closest('.wv-panel-header')) return;
      e.preventDefault();
      e.stopPropagation();
      panelEl.setPointerCapture(e.pointerId);
      isResizing = true;
      resizeDir = dir;
      dragStart = { x: e.clientX, y: e.clientY };
      rectStart = getCurrentRect();
    });

    // Also allow corner grip to initiate se resize
    var grip = panelEl.querySelector('.wv-resize-grip');
    if (grip) {
      grip.addEventListener('pointerdown', function (e) {
        if (currentMode !== 'floating') return;
        if (e.button !== 0) return;
        e.preventDefault();
        e.stopPropagation();
        panelEl.setPointerCapture(e.pointerId);
        isResizing = true;
        resizeDir = 'se';
        dragStart = { x: e.clientX, y: e.clientY };
        rectStart = getCurrentRect();
      });
    }

    panelEl.addEventListener('pointermove', function (e) {
      if (!isResizing || !rectStart) return;
      var dx = e.clientX - dragStart.x, dy = e.clientY - dragStart.y;
      var r = {
        left: rectStart.left,
        top: rectStart.top,
        width: rectStart.width,
        height: rectStart.height
      };

      if (resizeDir.indexOf('e') >= 0) r.width = rectStart.width + dx;
      if (resizeDir.indexOf('w') >= 0) { r.width = rectStart.width - dx; r.left = rectStart.left + dx; }
      if (resizeDir.indexOf('s') >= 0) r.height = rectStart.height + dy;
      if (resizeDir.indexOf('n') >= 0) { r.height = rectStart.height - dy; r.top = rectStart.top + dy; }

      // Enforce minimum size (prevent left/top from jumping when hitting min)
      if (r.width < MIN_PANEL_W) {
        if (resizeDir.indexOf('w') >= 0) r.left = rectStart.left + rectStart.width - MIN_PANEL_W;
        r.width = MIN_PANEL_W;
      }
      if (r.height < MIN_PANEL_H) {
        if (resizeDir.indexOf('n') >= 0) r.top = rectStart.top + rectStart.height - MIN_PANEL_H;
        r.height = MIN_PANEL_H;
      }

      applyPanelRect(r);
    });

    function stopResize() {
      if (!isResizing) return;
      isResizing = false;
      resizeDir = '';
      panelEl.style.cursor = '';
      savePanelRect();
      if (graph) fitGraphToContainer();
    }
    panelEl.addEventListener('pointerup', stopResize);
    panelEl.addEventListener('pointercancel', stopResize);
    panelEl.addEventListener('lostpointercapture', stopResize);
  }

  // Tooltips (MonadicTip) on the Workflow Viewer's controls, the panel's
  // (zoom / save / close) and the display-mode picker's in #config, shown
  // after a short wait (~150ms) instead of the browser's ~1.5s.
  var TIP_SELECTORS = '.wv-panel-controls [title], .wv-panel-controls [data-mtip], #wv-mode-segment [title], #wv-mode-segment [data-mtip]';
  function initButtonTooltips() {
    if (!window.MonadicTip) return;
    document.querySelectorAll(TIP_SELECTORS).forEach(function (el) {
      window.MonadicTip.attach(el, { delay: { show: 150, hide: 50 }, placement: 'bottom' });
    });
  }

  // In inline mode the same corner grip is repurposed as a vertical-only
  // height handle. Both this and setupResize attach a pointerdown to the
  // grip; each is mode-gated and only acts in its own mode.
  function setupInlineResize() {
    if (!panelEl) return;
    var grip = panelEl.querySelector('.wv-resize-grip');
    if (!grip) return;
    var inlineResizing = false;
    var startY = 0, startHeight = 0;

    grip.addEventListener('pointerdown', function (e) {
      if (currentMode !== 'inline') return;
      if (e.button !== 0) return;
      e.preventDefault();
      e.stopPropagation();
      grip.setPointerCapture(e.pointerId);
      inlineResizing = true;
      startY = e.clientY;
      startHeight = panelEl.getBoundingClientRect().height;
    });

    grip.addEventListener('pointermove', function (e) {
      if (!inlineResizing) return;
      var newH = Math.max(MIN_PANEL_H, startHeight + (e.clientY - startY));
      panelEl.style.height = newH + 'px';
      panelEl.style.maxHeight = 'none';
      if (graph) graph.sizeDidChange();
    });

    function stop() {
      if (!inlineResizing) return;
      inlineResizing = false;
      saveInlineHeight(panelEl.getBoundingClientRect().height);
      if (graph) fitGraphToContainer();
    }
    grip.addEventListener('pointerup', stop);
    grip.addEventListener('pointercancel', stop);
    grip.addEventListener('lostpointercapture', stop);
  }

  // ── SVG export ──────────────────────────────────────────────

  function buildExportCSS() {
    return [
      "foreignObject div { font-family: 'Segoe UI', system-ui, sans-serif; }",
      "foreignObject b { font-weight: 600; }",
      ".wv-scroll-text { overflow: hidden; }"
    ].join('\n');
  }

  // ── Real-time highlighting ─────────────────────────────────

  // requestAnimationFrame handles for node glow pulses  { cellId → rafId }
  var pulseFrames = {};

  // Start a smooth pulsing drop-shadow glow on an SVG node via rAF.
  // CSS filter:drop-shadow follows the element's alpha shape (rounded rect).
  // maxCycles: 0 = unlimited (default), >0 = settle to static glow after N cycles.
  function startNodePulse(cellId, node, isError, maxCycles) {
    stopNodePulse(cellId, node);
    var startTime = performance.now();
    var r = isError ? '239, 68, 68' : '59, 130, 246';
    var period = 1500; // ms per cycle
    var limit = maxCycles || 0;
    function frame(now) {
      var elapsed = now - startTime;
      if (limit > 0 && elapsed >= period * limit) {
        // Settle to a subtle static glow
        node.style.filter = 'drop-shadow(0 0 4px rgba(' + r + ', 0.45))';
        delete pulseFrames[cellId];
        return;
      }
      var t = (Math.sin(elapsed / 750 * Math.PI) + 1) / 2; // 0→1→0
      var blur = 2 + t * 8;       // 2px → 10px
      var opacity = 0.2 + t * 0.8; // 0.2 → 1.0
      node.style.filter = 'drop-shadow(0 0 ' + blur + 'px rgba(' + r + ', ' + opacity + '))';
      pulseFrames[cellId] = requestAnimationFrame(frame);
    }
    pulseFrames[cellId] = requestAnimationFrame(frame);
  }

  function stopNodePulse(cellId, node) {
    if (pulseFrames[cellId]) {
      cancelAnimationFrame(pulseFrames[cellId]);
      delete pulseFrames[cellId];
    }
    if (node) node.style.filter = '';
  }

  function stopAllNodePulses() {
    Object.keys(pulseFrames).forEach(function (id) {
      cancelAnimationFrame(pulseFrames[id]);
    });
    pulseFrames = {};
  }

  function applyHighlight(cell, className, maxCycles) {
    if (!graph || !cell) return;
    var state = graph.getView().getState(cell);
    if (!state || !state.shape || !state.shape.node) return;
    var node = state.shape.node;
    node.classList.add(className);
    // For node highlights, use filter:drop-shadow() with rAF-driven pulse.
    // state.shape.node is an SVG element; drop-shadow follows the shape's
    // alpha channel, producing a rounded glow that extends outside the border.
    if (className === 'wv-node-active' || className === 'wv-node-error') {
      startNodePulse(cell.id || className, node, className === 'wv-node-error', maxCycles);
    }
  }

  function removeHighlight(cell, className) {
    if (!graph || !cell) return;
    var state = graph.getView().getState(cell);
    if (!state || !state.shape || !state.shape.node) return;
    var node = state.shape.node;
    node.classList.remove(className);
    if (className === 'wv-node-active' || className === 'wv-node-error') {
      stopNodePulse(cell.id || className, node);
    }
  }

  function clearAllHighlights() {
    var classes = ['wv-node-active', 'wv-edge-active', 'wv-node-error'];
    if (!graph) return;
    stopAllNodePulses();
    var parent = graph.getDefaultParent();
    if (!parent || !parent.children) return;
    var view = graph.getView();
    parent.children.forEach(function (cell) {
      var state = view.getState(cell);
      if (state && state.shape && state.shape.node) {
        var node = state.shape.node;
        classes.forEach(function (c) {
          node.classList.remove(c);
        });
        node.style.filter = '';
      }
    });
    activeStage = null;
  }

  function setStageInternal(stage) {
    if (!graph || !panelEl || panelEl.classList.contains('wv-panel-collapsed')) return;
    clearAllHighlights();
    if (activeTool) { activeTool = null; resetToolHeading(); }
    activeStage = stage;

    if (stage === 'done') return; // Clear only

    if (stage === 'error') {
      if (cellsByType['model']) {
        applyHighlight(cellsByType['model'], 'wv-node-error');
      }
      return;
    }

    // Stage → active node types
    var nodeMap = {
      'input': ['input'],
      'prompt': ['input', 'prompt'],
      'model': ['input', 'prompt', 'model'],
      'tools': ['input', 'prompt', 'model', 'toolGroup'],
      'response': ['input', 'prompt', 'model', 'response']
    };

    var activeNodes = nodeMap[stage] || [];
    var primaryNode = activeNodes[activeNodes.length - 1];

    // Pulse-glow on primary node.
    if (primaryNode === 'toolGroup') {
      toolCells.forEach(function (cell) { applyHighlight(cell, 'wv-node-active', 0); });
    } else if (primaryNode && cellsByType[primaryNode]) {
      applyHighlight(cellsByType[primaryNode], 'wv-node-active', 0);
    }

    // Flow-animate edges along the chain
    var flowChain = ['input', 'prompt', 'model', 'response'];
    for (var i = 0; i < flowChain.length - 1; i++) {
      var fromType = flowChain[i], toType = flowChain[i + 1];
      if (activeNodes.indexOf(fromType) >= 0 && activeNodes.indexOf(toType) >= 0) {
        var fromCell = cellsByType[fromType], toCell = cellsByType[toType];
        if (fromCell && toCell) {
          var key = fromCell.id + '\u2192' + toCell.id;
          if (edgesByKey[key]) applyHighlight(edgesByKey[key], 'wv-edge-active');
        }
      }
    }

    // tools: the edge from the model to each box of tools
    if (stage === 'tools' && cellsByType['model']) {
      toolCells.forEach(function (cell) {
        var tk = cellsByType['model'].id + '\u2192' + cell.id;
        if (edgesByKey[tk]) applyHighlight(edgesByKey[tk], 'wv-edge-active');
      });
    }

  }

  // ── Active tool display ────────────────────────────────────

  function setActiveToolInternal(toolName, callCount) {
    if (!graph || !panelEl || panelEl.classList.contains('wv-panel-collapsed')) return;
    activeTool = toolName;
    if (!toolName) return;
    var displayName = titleCase(toolName.replace(/_/g, ' '));
    var countStr = callCount ? ' (' + callCount + ')' : '';
    var holder = toolCells.find(function (cell) { return cell.toolNames.indexOf(toolName) >= 0; }) || toolCells[0];
    toolCells.forEach(function (cell) {
      var node = toolCellNode(cell);
      if (!node) return;
      var headingEl = node.querySelector('b');
      if (headingEl) {
        if (cell === holder) headingEl.innerHTML = escHtml(cell.toolHeading) + ' <span style="font-weight:normal;opacity:0.7">\u2014 ' + escHtml(displayName) + countStr + '</span>';
        else headingEl.textContent = cell.toolHeading;
      }
      node.querySelectorAll('[data-tool]').forEach(function (span) {
        var active = span.getAttribute('data-tool') === toolName;
        span.style.fontWeight = active ? 'bold' : '';
        span.style.color = active ? colours().toolBdr : '';
      });
    });
  }

  function toolCellNode(cell) {
    var state = graph ? graph.getView().getState(cell) : null;
    return (state && state.shape && state.shape.node) || null;
  }

  function resetToolHeading() {
    toolCells.forEach(function (cell) {
      var node = toolCellNode(cell);
      if (!node) return;
      var headingEl = node.querySelector('b');
      if (headingEl) headingEl.textContent = cell.toolHeading;
      node.querySelectorAll('[data-tool]').forEach(function (span) {
        span.style.fontWeight = '';
        span.style.color = '';
      });
    });
  }

  // ── Public API ─────────────────────────────────────────────

  return {
    init: async function () {
      if (initialised) return;
      // Lazy-load maxgraph on first use (~608 KB deferred)
      if (typeof window.maxgraph === 'undefined' && window.LazyLoader) {
        try { await window.LazyLoader.maxgraph(); } catch (e) { /* ignore */ }
      }
      if (typeof window.maxgraph === 'undefined') {
        console.warn('[WorkflowViewer] maxGraph not loaded');
        // Surface the failure and offer a retry rather than returning
        // silently with initialised=false (a rejected LazyLoader promise is
        // not cached, so the retry reaches the network; see lazy-loader.js).
        var errContainer = $id('workflow-viewer-container');
        if (errContainer) {
          var tFn = function (key, fallback) {
            if (typeof i18next !== 'undefined' && i18next.t) {
              var v = i18next.t(key);
              if (v && v !== key) return v;
            }
            return fallback;
          };
          errContainer.innerHTML = '';
          var msg = document.createElement('div');
          msg.className = 'wv-load-error';
          var msgText = document.createElement('span');
          msgText.textContent = tFn('ui.workflowViewerLoadFailed',
            'Failed to load the workflow viewer.');
          var retryBtn = document.createElement('button');
          retryBtn.className = 'btn btn-sm btn-secondary ms-2';
          retryBtn.textContent = tFn('ui.workflowViewerRetry', 'Retry');
          var selfRetry = this;
          retryBtn.addEventListener('click', function () {
            // Clear the error before retrying — a successful init does not
            // wipe the container, so the message would linger otherwise.
            if (msg.parentNode) msg.parentNode.removeChild(msg);
            selfRetry.init();
          });
          msg.appendChild(msgText);
          msg.appendChild(retryBtn);
          errContainer.appendChild(msg);
        }
        return;
      }
      Graph = window.maxgraph.Graph;
      HierarchicalLayout = window.maxgraph.HierarchicalLayout;
      Rectangle = window.maxgraph.Rectangle;
      Point = window.maxgraph.Point;
      panelEl = $id('workflow-viewer-panel');
      container = $id('workflow-viewer-container');
      if (!panelEl || !container) { console.warn('[WorkflowViewer] Panel not found'); return; }
      // Move panel to body so position:fixed is relative to viewport,
      // not constrained by any ancestor with transform/filter/will-change
      if (panelEl.parentNode !== document.body) {
        document.body.appendChild(panelEl);
      }
      var self = this;
      // 3-state segment control in #config replaces the old toolbar toggle.
      // setDisplayMode itself handles queueing the current app on first
      // transition out of 'hidden', so no extra logic is needed here.
      ['hidden', 'inline', 'floating'].forEach(function (mode) {
        var b = $id('wv-mode-' + mode);
        $on(b, 'click', function () { self.setDisplayMode(mode); });
      });
      var closeBtn = $id('wv-close');
      $on(closeBtn, 'click', function () {
        // X close on the floating panel restores the mode that was active
        // before the user popped out into floating. Falls back to hidden
        // if no such mode is remembered (e.g., close from non-floating).
        if (currentMode === 'floating' && modeBeforeFloating) {
          self.setDisplayMode(modeBeforeFloating);
        } else {
          self.setDisplayMode('hidden');
        }
      });
      var zi = $id('wv-zoom-in'), zo = $id('wv-zoom-out'), zf = $id('wv-zoom-fit');
      $on(zi, 'click', function () { if (graph) graph.zoomIn(); });
      $on(zo, 'click', function () { if (graph) graph.zoomOut(); });
      $on(zf, 'click', function () { fitGraphToContainer(); });
      var saveBtn = $id('wv-save-svg');
      $on(saveBtn, 'click', function () { self.downloadSvg(); });
      setupTooltips(); setupClickHandler(); buildLegend();
      setupDrag(); setupResize(); setupInlineResize();
      initButtonTooltips();
      // Load persisted panel rect (applied when panel opens)
      panelRect = loadPanelRect() || defaultRect();
      // Refresh graph colours when theme changes
      themeHandler = function () {
        if (graph && currentData && container) {
          if (panelEl && !panelEl.classList.contains('wv-panel-collapsed')) {
            refreshGraph();
          } else {
            needsRefreshOnOpen = true;
          }
        }
        buildLegend();
      };
      window.addEventListener('theme-applied', themeHandler);
      // Viewport resize: floating mode re-clamps the saved rect; inline mode
      // recomputes the dynamic height so the panel keeps fitting the space
      // above the Start Session button.
      window.addEventListener('resize', function () {
        if (currentMode === 'floating') {
          if (panelRect && panelEl && !panelEl.classList.contains('wv-panel-collapsed')) {
            applyPanelRect(panelRect);
          }
        } else if (currentMode === 'inline') {
          applyInlineHeight();
        }
      });
      // ResizeObserver: detect container becoming visible (e.g. session start with panel open)
      if (typeof ResizeObserver !== 'undefined') {
        var resizeTimer = null;
        new ResizeObserver(function () {
          if (skipNextResize || !graph || !container || container.clientWidth === 0) return;
          clearTimeout(resizeTimer);
          resizeTimer = setTimeout(function () {
            // Shown again where it has another height to take: sized and
            // fitted afresh.
            if (inlineHeightStale()) { applyInlineHeight(); return; }
            if (!restoreViewState()) fitGraphToContainer();
          }, 80);
        }).observe(container);
      }
      settingHandler = function (e) {
        if (e.target && SHOWN_SETTINGS.indexOf(e.target.id) >= 0) self.refresh();
      };
      document.addEventListener('change', settingHandler);
      // Told of each character typed there: drawn again only when a text
      // appears or goes.
      additionalHandler = function () {
        if (hasAdditionalPrompt() !== additionalShown) self.refresh();
      };
      document.addEventListener('own-instructions-change', additionalHandler);
      initialised = true;
      // Self-subscribe to #apps change so the viewer reacts regardless of
      // when other listeners are registered. utilities.js also calls
      // loadApp on change; the dedup in _doLoadApp call sites + currentApp
      // check below prevents double-fetch.
      var appsForSubscribe = $id('apps');
      if (appsForSubscribe) {
        appsForSubscribe.addEventListener('change', function () {
          if (!initialised) return;
          var v = this.value;
          if (!v) return;
          if (v === currentApp && currentData) return; // already showing this app
          self.loadApp(v);
        });
        // Snap the current #apps value if WS populated it before our
        // listener was registered. The change event already fired and we
        // missed it, so capture the value into pendingApp now.
        if (appsForSubscribe.value && !pendingApp && !currentApp) {
          pendingApp = appsForSubscribe.value;
        }
      }
      // Restore the "mode before floating" preference so X close after a
      // reload-during-floating still returns to inline (or whatever the
      // user had before popping out).
      modeBeforeFloating = loadModeBeforeFloating();
      // Restore previously chosen display mode. Default is 'inline' so
      // first-time users see the workflow graph immediately.
      var savedMode = loadDisplayMode();
      if (savedMode !== 'hidden') {
        requestAnimationFrame(function () { self.setDisplayMode(savedMode); });
      } else {
        updateSegmentControl('hidden');
      }
    },
    // Switch display mode: 'hidden' | 'inline' | 'floating'. Hidden parks the
    // panel with display:none. Inline reparents to #workflow-viewer-inline-host
    // (inside #config) and applies .wv-panel-inline for static positioning +
    // max-height scroll. Floating reparents to <body> for position:fixed and
    // restores the saved drag/resize rect. Mode is persisted in localStorage.
    setDisplayMode: function (mode) {
      // Bail if the instance was destroyed (esp. in tests where a pending
      // rAF from a previous WorkflowViewer instance may still be in flight).
      if (!initialised) return;
      if (mode !== 'hidden' && mode !== 'inline' && mode !== 'floating') return;
      if (!panelEl) return;
      if (mode === currentMode) { updateSegmentControl(mode); return; }
      var previousMode = currentMode;
      // Entering floating: remember where we came from so the X close button
      // can return to that mode instead of always falling back to hidden.
      if (mode === 'floating' && previousMode !== 'floating') {
        modeBeforeFloating = previousMode;
        saveModeBeforeFloating(previousMode);
      }
      // Note: we intentionally do NOT saveViewState here. Cross-mode
      // transitions change the container size, so any saved scale/translate
      // would mis-fit when later restored. Per-app view state is still
      // captured by _doLoadApp when the user switches apps. We also drop
      // any cached state for the current app so the ResizeObserver fired
      // by the reparent falls through to fitGraphToContainer.
      if (currentApp && viewStates[currentApp]) delete viewStates[currentApp];
      // When making the viewer visible, ensure the current app dropdown
      // selection is queued for load. Covers (a) first-time mode restore at
      // init where currentApp is null, and (b) switching display modes
      // after the user changed apps while the viewer was hidden.
      if (mode !== 'hidden') {
        var appsSel = $id('apps');
        var n = appsSel ? appsSel.value : null;
        if (n && n !== currentApp && !pendingApp) pendingApp = n;
      }
      currentMode = mode;
      saveDisplayMode(mode);
      updateSegmentControl(mode);

      if (mode === 'hidden') {
        if (previousMode === 'floating') {
          panelRect = getCurrentRect();
          savePanelRect();
        }
        panelEl.classList.add('wv-panel-collapsed');
        hideTooltip();
        return;
      }

      // mode is 'inline' or 'floating'
      panelEl.classList.remove('wv-panel-collapsed');

      if (mode === 'inline') {
        var host = $id('workflow-viewer-inline-host');
        if (host && panelEl.parentNode !== host) host.appendChild(panelEl);
        panelEl.classList.add('wv-panel-inline');
        // Clear inline positioning styles left over from floating mode so the
        // .wv-panel-inline CSS rules can govern layout.
        panelEl.style.left = '';
        panelEl.style.top = '';
        panelEl.style.right = '';
        panelEl.style.bottom = '';
        panelEl.style.width = '';
        panelEl.style.height = '';
        // applyInlineHeight reads getBoundingClientRect, so defer until the
        // reparent + class change have produced a settled layout.
        requestAnimationFrame(applyInlineHeight);
      } else {
        // floating
        if (panelEl.parentNode !== document.body) document.body.appendChild(panelEl);
        panelEl.classList.remove('wv-panel-inline');
        applyPanelRect(panelRect || defaultRect());
      }

      var self = this;
      // Double rAF lets the browser settle layout (reparent + class change)
      // before we measure container dimensions for fitting.
      requestAnimationFrame(function () { requestAnimationFrame(function () {
        if (!initialised) return;
        // Defensive: WS-driven #apps population can land between the early
        // pendingApp pickup above and this rAF. Re-read #apps now so first
        // paint after a hard reload still loads the graph automatically.
        if (!pendingApp && !currentApp && currentMode !== 'hidden') {
          var sel = $id('apps');
          if (sel && sel.value) pendingApp = sel.value;
        }
        if (pendingApp) { self._doLoadApp(pendingApp); pendingApp = null; }
        else if (needsRefreshOnOpen && currentData) {
          needsRefreshOnOpen = false;
          refreshGraph();
        } else if (graph) {
          // Cross-mode transitions change container dimensions, so saved
          // view state (scale/translate computed in another container size)
          // would mis-fit. Always re-fit instead of restoring.
          graph.sizeDidChange();
          fitGraphToContainer();
        }
      }); });
    },
    // Backwards-compatible shims around setDisplayMode for external callers.
    open: function () { this.setDisplayMode('floating'); },
    close: function () { this.setDisplayMode('hidden'); },
    toggle: function () {
      this.setDisplayMode(currentMode === 'hidden' ? 'floating' : 'hidden');
    },
    isOpen: function () { return currentMode !== 'hidden'; },
    loadApp: function (name) {
      if (!name) return;
      // Dedup: the same app is already loading or loaded. _doLoadApp sets
      // currentApp synchronously before the fetch starts, so a second
      // loadApp call for the same app during the in-flight fetch is also
      // caught here. This guards against the manual-change path firing
      // both utilities.js's listener AND monadic.js's listener (which
      // calls proceedWithAppChange → loadApp).
      if (name === currentApp) return;
      // If the module isn't fully initialised yet (maxgraph still loading,
      // or DOM nodes not resolved), queue the app for setDisplayMode's rAF
      // to pick up once init completes.
      if (!container || !Graph) { pendingApp = name; return; }
      if (this.isOpen()) { this._doLoadApp(name); return; }
      // Visible mode not entered yet — queue for the next setDisplayMode.
      pendingApp = name;
    },
    // Trigger a re-render without re-fetching. Useful when runtime state
    // that influences the graph changes (auto_speech toggle, TTS/STT
    // provider swap) — buildGraphData reads window.params each call, so
    // refreshGraph() picks up the new values automatically.
    // Hidden, it is drawn again when it is next shown.
    refresh: function () {
      if (!this.isOpen()) { needsRefreshOnOpen = true; return; }
      if (!currentData) return;
      refreshGraph();
    },
    // Force a fresh fit to the container's CURRENT size. Called when a
    // surrounding panel finishes its expand animation (mid-animation resize
    // events can have fitted the graph to a partially-expanded height).
    refit: function () {
      if (!this.isOpen() || !graph) return;
      fitGraphToContainer();
    },
    // Re-FETCH the current app's graph (server-side state such as the
    // session's dynamically unlocked tools changed). refresh() alone would
    // re-render stale data, so drop the dedup guard and load again.
    reloadCurrent: function () {
      if (!currentApp) return;
      var name = currentApp;
      currentApp = null;
      this.loadApp(name);
    },
    _doLoadApp: function (name) {
      if (!container || !Graph || !name) return;
      saveViewState(); // Save current app's view before switching
      currentApp = name; currentData = null; updateTitle(null);
      showMessage('fas fa-spinner fa-spin me-2', 'ui.workflowViewerLoading', 'Loading…');
      fetch('/api/app/' + encodeURIComponent(name) + '/graph' + (typeof window.monadicTabQuery === 'function' ? window.monadicTabQuery() : ''))
        .then(function (r) { if (!r.ok) throw new Error('HTTP ' + r.status); return r.json(); })
        .then(function (data) {
          if (data.error) throw new Error(data.error);
          currentData = data;
          updateTitle(data.display_name || data.app_name || name);
          // Start with all shared tool groups collapsed so the initial graph
          // stays compact; the user expands individual groups as needed.
          if (!expandedGroups[currentApp]) {
            expandedGroups[currentApp] = new Set();
          }
          container.innerHTML = '';
          createGraph();
          renderGraph(buildGraphData(data, getExpanded()));
          if (inlineHeightStale()) applyInlineHeight();
        })
        .catch(function (err) {
          showMessage('fas fa-exclamation-triangle me-2', 'ui.workflowViewerGraphFailed', 'The workflow could not be shown.');
          console.error('[WorkflowViewer]', err);
        });
    },
    destroy: function () {
      if (graph) { graph.destroy(); graph = null; }
      hideTooltip();
      if (tooltip && tooltip.parentNode) { tooltip.parentNode.removeChild(tooltip); tooltip = null; }
      if (themeHandler) { window.removeEventListener('theme-applied', themeHandler); themeHandler = null; }
      if (settingHandler) { document.removeEventListener('change', settingHandler); settingHandler = null; }
      if (additionalHandler) { document.removeEventListener('own-instructions-change', additionalHandler); additionalHandler = null; }
      // Let go of the tooltips initButtonTooltips attached, so they do not
      // stay when the module is made again (e.g. in tests).
      if (window.MonadicTip) {
        document.querySelectorAll(TIP_SELECTORS).forEach(function (el) {
          var tip = window.MonadicTip.get(el);
          if (tip) tip.dispose();
        });
      }
      currentApp = null; currentData = null; pendingApp = null;
      viewStates = {}; expandedGroups = {}; initialised = false;
      stopAllNodePulses();
      cellsByType = {}; edgesByKey = {}; activeStage = null; activeTool = null;
      isDragging = false; isResizing = false; resizeDir = '';
      needsRefreshOnOpen = false;
    },
    exportSvg: function (opts) {
      opts = opts || {};
      if (!graph || !container) return null;
      var svgRoot = container.querySelector('svg');
      if (!svgRoot) return null;

      // Reset view to 1:1 for accurate bounds, then restore
      var view = graph.getView();
      var savedScale = view.scale, savedTx = view.translate.x, savedTy = view.translate.y;
      view.scaleAndTranslate(1, 0, 0);
      view.scaleAndTranslate(savedScale, savedTx, savedTy);

      var clone = svgRoot.cloneNode(true);

      // Compute actual content bounds from SVG shape elements.
      // graph.getGraphBounds() can return incorrect values when the graph
      // layout uses offsets that don't match SVG coordinates, so we prefer
      // scanning the real elements. Falls back to getGraphBounds() when
      // no shape elements are found (e.g. in test environments).
      var pad = opts.padding || 30;
      var minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
      clone.querySelectorAll('rect, circle, ellipse').forEach(function(el) {
        var x = parseFloat(el.getAttribute('x') || el.getAttribute('cx') || 0);
        var y = parseFloat(el.getAttribute('y') || el.getAttribute('cy') || 0);
        var w = parseFloat(el.getAttribute('width') || el.getAttribute('r') || 0);
        var h = parseFloat(el.getAttribute('height') || el.getAttribute('r') || 0);
        if (!isNaN(x) && !isNaN(w)) { minX = Math.min(minX, x); maxX = Math.max(maxX, x + w); }
        if (!isNaN(y) && !isNaN(h)) { minY = Math.min(minY, y); maxY = Math.max(maxY, y + h); }
      });
      var vbX, vbY, vbW, vbH;
      if (minX !== Infinity) {
        vbX = minX - pad; vbY = minY - pad;
        vbW = (maxX - minX) + pad * 2; vbH = (maxY - minY) + pad * 2;
      } else {
        // Fallback to graph.getGraphBounds() (test environments, simple graphs)
        var bounds = graph.getGraphBounds();
        if (!bounds || bounds.width === 0) return null;
        vbX = bounds.x - pad; vbY = bounds.y - pad;
        vbW = bounds.width + pad * 2; vbH = bounds.height + pad * 2;
      }
      clone.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
      clone.setAttribute('xmlns:xhtml', 'http://www.w3.org/1999/xhtml');
      clone.setAttribute('viewBox', [vbX, vbY, vbW, vbH].join(' '));
      var width = opts.width || 800;
      clone.setAttribute('width', String(width));
      clone.setAttribute('height', String(Math.round(width * vbH / vbW)));

      // Embed CSS for fonts
      var styleEl = document.createElementNS('http://www.w3.org/2000/svg', 'style');
      styleEl.textContent = buildExportCSS();
      clone.insertBefore(styleEl, clone.firstChild);

      var serializer = new XMLSerializer();
      return '<?xml version="1.0" encoding="UTF-8"?>\n' + serializer.serializeToString(clone);
    },
    // Trigger a browser download of the current graph as an .svg file.
    // Filename derives from the current app's display name (slug), then
    // from its app name when the display name has no ASCII letters (a
    // Japanese name, say). No-op when the graph hasn't loaded yet.
    downloadSvg: function (opts) {
      var svg = this.exportSvg(opts);
      if (!svg) return false;
      var slugOf = function (name) {
        return name ? String(name).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') : '';
      };
      var slug = (currentData && (slugOf(currentData.display_name) || slugOf(currentData.app_name))) || 'workflow';
      var blob = new Blob([svg], { type: 'image/svg+xml' });
      var url = URL.createObjectURL(blob);
      var a = document.createElement('a');
      a.href = url;
      a.download = 'workflow-' + slug + '.svg';
      document.body.appendChild(a);
      a.click();
      document.body.removeChild(a);
      // Defer revocation so the download has time to start.
      setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
      return true;
    },
    setStage: function (stage) {
      setStageInternal(stage);
    },
    setActiveTool: function (toolName, callCount) {
      setActiveToolInternal(toolName, callCount);
    },
    clearHighlights: function () {
      clearAllHighlights();
    }
  };
})();

document.addEventListener('DOMContentLoaded', function () { WorkflowViewer.init(); });
if (typeof window !== 'undefined') window.WorkflowViewer = WorkflowViewer;
if (typeof module !== 'undefined' && module.exports) module.exports = WorkflowViewer;
