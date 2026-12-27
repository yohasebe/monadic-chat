/**
 * @jest-environment jsdom
 */

const fs = require('fs');
const path = require('path');

// ── PointerEvent polyfill for jsdom ──────────────────────────
if (typeof PointerEvent === 'undefined') {
  class PointerEvent extends MouseEvent {
    constructor(type, params = {}) {
      super(type, params);
      this.pointerId = params.pointerId || 0;
      this.pointerType = params.pointerType || 'mouse';
    }
  }
  global.PointerEvent = PointerEvent;
}

// ── Minimal maxGraph mock ─────────────────────────────────────
// Only the subset used by workflow-viewer.js

function createMockGraph() {
  const cells = {};
  let idCounter = 0;

  const graph = {
    setHtmlLabels: jest.fn(),
    setCellsMovable: jest.fn(),
    setCellsResizable: jest.fn(),
    setCellsEditable: jest.fn(),
    setCellsCloneable: jest.fn(),
    setCellsDeletable: jest.fn(),
    setCellsDisconnectable: jest.fn(),
    setConnectable: jest.fn(),
    setCellsSelectable: jest.fn(),
    setAutoSizeCells: jest.fn(),
    setPanning: jest.fn(),
    getPlugin: jest.fn(() => ({ useLeftButtonForPanning: false, ignoreCell: false })),
    getDefaultParent: jest.fn(() => ({})),
    insertVertex: jest.fn((parent, id, label, x, y, w, h, style) => {
      const cell = {
        id: id || 'auto_' + (++idCounter),
        value: label,
        geometry: { x, y, width: w, height: h },
        style,
        setVisible: jest.fn(function (v) { this._visible = v; }),
        _visible: true,
      };
      cells[cell.id] = cell;
      return cell;
    }),
    insertEdge: jest.fn((parent, id, label, src, tgt, style) => {
      return { id: id, source: src, target: tgt, style, geometry: { points: null } };
    }),
    batchUpdate: jest.fn((fn) => fn()),
    getView: jest.fn(() => ({
      scaleAndTranslate: jest.fn(),
      scale: 1,
      translate: { x: 0, y: 0 },
      getState: jest.fn(() => null),
    })),
    getGraphBounds: jest.fn(() => ({ x: 0, y: 0, width: 400, height: 600 })),
    getCellAt: jest.fn(() => null),
    zoomIn: jest.fn(),
    zoomOut: jest.fn(),
    refresh: jest.fn(),
    sizeDidChange: jest.fn(),
    destroy: jest.fn(),
    _cells: cells,
  };

  return graph;
}

function setupMaxgraphMock() {
  window.maxgraph = {
    Graph: jest.fn(function (container) {
      return createMockGraph();
    }),
    HierarchicalLayout: jest.fn(function () {
      return {
        orientation: 'north',
        intraCellSpacing: 0,
        interRankCellSpacing: 0,
        interHierarchySpacing: 0,
        disableEdgeStyle: false,
        execute: jest.fn(),
      };
    }),
    Rectangle: jest.fn(function (x, y, w, h) {
      return { x, y, width: w, height: h };
    }),
    Point: jest.fn(function (x, y) {
      return { x, y };
    }),
  };
}

function setupDOM() {
  document.body.innerHTML = `
    <div id="workflow-viewer-panel" class="wv-panel-collapsed">
      <div class="wv-panel-header">
        <span class="wv-panel-title">
          <span id="workflowViewerLabel"></span>
        </span>
        <div class="wv-panel-controls">
          <button id="wv-close"></button>
        </div>
      </div>
      <div id="workflow-viewer-container" style="width:800px;height:230px;"></div>
      <div class="wv-panel-footer">
        <div class="workflow-viewer-legend"></div>
        <span class="wv-resize-grip"></span>
      </div>
    </div>
    <div id="wv-mode-segment">
      <button id="wv-mode-hidden"></button>
      <button id="wv-mode-inline" class="active"></button>
      <button id="wv-mode-floating"></button>
    </div>
    <div id="workflow-viewer-inline-host"></div>
    <button id="wv-zoom-in"></button>
    <button id="wv-zoom-out"></button>
    <button id="wv-zoom-fit"></button>
    <button id="wv-save-svg"></button>
    <select id="apps"><option value="TestApp" selected>TestApp</option></select>
  `;
}

function loadWorkflowViewer() {
  const filePath = path.join(__dirname, '../../docker/services/ruby/public/js/monadic/workflow-viewer.js');
  const code = fs.readFileSync(filePath, 'utf8');
  eval(code);
}

// ── Sample API data ───────────────────────────────────────────

const SAMPLE_MINIMAL = {
  app_name: 'TestApp',
  display_name: 'Test App',
  provider: 'openai',
  models: ['gpt-4o'],
  core: { temperature: 0.5 },
  tools: [],
  shared_tool_groups: [],
  agents: {},
  features: {},
  system_prompt: 'You are a helpful assistant.',
};

const SAMPLE_FULL = {
  app_name: 'ResearchAssistant',
  display_name: 'Research Assistant',
  provider: 'openai',
  models: ['gpt-4o', 'gpt-4o-mini'],
  core: { temperature: 0.3, reasoning_effort: 'medium', context_size: 20, max_tokens: 4000 },
  tools: [
    { name: 'fetch_web_content', description: 'Fetch content from a URL' },
    { name: 'run_code', description: 'Execute code' },
  ],
  shared_tool_groups: [
    { name: 'web_browsing', tool_names: ['navigate_to', 'screenshot', 'click_element'] },
    { name: 'file_tools', tool_names: ['read_file', 'write_file'] },
  ],
  agents: { code_agent: 'gpt-4o-mini' },
  features: { websearch: true, math: true, image_generation: false },
  system_prompt: 'You are a research assistant with web browsing capabilities.',
  input_types: ['text', 'image'],
  output_types: ['text', 'html'],
};

// Presses a drawn box the way a click on it does, and returns the box as it
// is drawn afterwards. The press lands on the heading, or on the given row
// of the body (0 is the first). A heading is 37 high and a row 22.
function pressBox(vertices, heading, row) {
  const drawn = () => [...vertices].reverse().find(v => v.value.includes(heading));
  const graph = window.maxgraph.Graph.mock.results.slice(-1)[0].value;
  graph.getCellAt = jest.fn(() => drawn());
  const container = document.getElementById('workflow-viewer-container');
  const y = drawn().geometry.y + (row === undefined ? 1 : 37 + row * 22 + 1);
  ['pointerdown', 'pointerup'].forEach((type) => {
    container.dispatchEvent(new MouseEvent(type, { clientX: 1, clientY: y, bubbles: true }));
  });
  return drawn();
}

// ── Tests ─────────────────────────────────────────────────────

// Force hidden display mode at test start so init() does not auto-trigger
// setDisplayMode('inline') → fetch on each describe's beforeEach. Tests that
// need to verify other modes call setDisplayMode explicitly.
beforeEach(() => {
  try { localStorage.setItem('wv-display-mode', 'hidden'); } catch (_) {}
});

describe('WorkflowViewer', () => {
  beforeEach(() => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    setupMaxgraphMock();
    setupDOM();
    loadWorkflowViewer();
    window.WorkflowViewer.init();
  });

  afterEach(() => {
    if (window.WorkflowViewer) {
      window.WorkflowViewer.destroy();
    }
    document.body.innerHTML = '';
  });

  describe('Initialization', () => {
    test('should expose WorkflowViewer on window', () => {
      expect(window.WorkflowViewer).toBeDefined();
    });

    test('should have required public methods', () => {
      expect(typeof window.WorkflowViewer.init).toBe('function');
      expect(typeof window.WorkflowViewer.toggle).toBe('function');
      expect(typeof window.WorkflowViewer.loadApp).toBe('function');
      expect(typeof window.WorkflowViewer.isOpen).toBe('function');
      expect(typeof window.WorkflowViewer.open).toBe('function');
      expect(typeof window.WorkflowViewer.close).toBe('function');
      expect(typeof window.WorkflowViewer.destroy).toBe('function');
      expect(typeof window.WorkflowViewer.exportSvg).toBe('function');
      expect(typeof window.WorkflowViewer.downloadSvg).toBe('function');
    });

    test('should not crash when init is called twice', () => {
      expect(() => window.WorkflowViewer.init()).not.toThrow();
    });

    test('should build legend on init', () => {
      const legend = document.querySelector('.workflow-viewer-legend');
      const items = legend.querySelectorAll('.wv-legend-item');
      // Input/Response, Speech (STT/TTS), Prompt, Model, Tool, Agent, Feature, History
      expect(items.length).toBe(8);
    });
  });

  describe('Graceful degradation', () => {
    test('should not crash when maxGraph is missing', () => {
      delete window.WorkflowViewer;
      delete window.maxgraph;
      setupDOM();
      const spy = jest.spyOn(console, 'warn').mockImplementation(() => {});
      loadWorkflowViewer();
      window.WorkflowViewer.init();
      expect(spy).toHaveBeenCalledWith('[WorkflowViewer] maxGraph not loaded');
      spy.mockRestore();
    });

    test('should not crash when panel element is missing', () => {
      delete window.WorkflowViewer;
      setupMaxgraphMock();
      document.body.innerHTML = ''; // Remove all DOM
      const spy = jest.spyOn(console, 'warn').mockImplementation(() => {});
      loadWorkflowViewer();
      window.WorkflowViewer.init();
      expect(spy).toHaveBeenCalledWith('[WorkflowViewer] Panel not found');
      spy.mockRestore();
    });

    // A failed maxgraph load shows an error with a retry button instead of
    // an empty frame.
    test('shows an error with a working retry button when maxGraph fails to load', async () => {
      delete window.WorkflowViewer;
      delete window.maxgraph;
      setupDOM();
      const spy = jest.spyOn(console, 'warn').mockImplementation(() => {});
      loadWorkflowViewer();
      await window.WorkflowViewer.init();

      const err = document.querySelector('#workflow-viewer-container .wv-load-error');
      expect(err).not.toBeNull();
      const btn = err.querySelector('button');
      expect(btn.textContent).toBe('Retry');

      // Retry succeeds once maxgraph is available again — and the error
      // is cleared first so it cannot linger under the graph.
      setupMaxgraphMock();
      btn.click();
      await new Promise((resolve) => setTimeout(resolve, 0));
      expect(document.querySelector('#workflow-viewer-container .wv-load-error')).toBeNull();
      spy.mockRestore();
    });
  });

  describe('isOpen', () => {
    test('should return false in hidden mode', () => {
      expect(window.WorkflowViewer.isOpen()).toBe(false);
    });

    test('should return true after setDisplayMode("floating")', () => {
      window.WorkflowViewer.setDisplayMode('floating');
      expect(window.WorkflowViewer.isOpen()).toBe(true);
    });

    test('should return true after setDisplayMode("inline")', () => {
      window.WorkflowViewer.setDisplayMode('inline');
      expect(window.WorkflowViewer.isOpen()).toBe(true);
    });
  });

  describe('open/close', () => {
    test('open should remove collapsed class', () => {
      window.WorkflowViewer.open();
      expect(document.getElementById('workflow-viewer-panel').classList.contains('wv-panel-collapsed')).toBe(false);
    });

    test('close should add collapsed class', () => {
      window.WorkflowViewer.open();
      window.WorkflowViewer.close();
      expect(document.getElementById('workflow-viewer-panel').classList.contains('wv-panel-collapsed')).toBe(true);
    });

    test('open should mark floating segment button as active', () => {
      window.WorkflowViewer.open();
      expect(document.getElementById('wv-mode-floating').classList.contains('active')).toBe(true);
      expect(document.getElementById('wv-mode-hidden').classList.contains('active')).toBe(false);
    });

    test('close should mark hidden segment button as active', () => {
      window.WorkflowViewer.open();
      window.WorkflowViewer.close();
      expect(document.getElementById('wv-mode-hidden').classList.contains('active')).toBe(true);
      expect(document.getElementById('wv-mode-floating').classList.contains('active')).toBe(false);
    });
  });

  describe('Floating panel', () => {
    test('should have resize grip element in footer', () => {
      const grip = document.querySelector('#workflow-viewer-panel .wv-resize-grip');
      expect(grip).not.toBeNull();
    });

    test('open should apply panel position styles', () => {
      window.WorkflowViewer.open();
      const panel = document.getElementById('workflow-viewer-panel');
      // Panel should have explicit position styles set by applyPanelRect
      expect(panel.style.width).toBeTruthy();
      expect(panel.style.height).toBeTruthy();
      expect(panel.style.left).toBeTruthy();
      expect(panel.style.top).toBeTruthy();
    });

    test('close should save panel rect to localStorage', () => {
      const spy = jest.spyOn(Storage.prototype, 'setItem');
      window.WorkflowViewer.open();
      window.WorkflowViewer.close();
      const lsCalls = spy.mock.calls.filter(c => c[0] === 'wv-panel-rect');
      expect(lsCalls.length).toBeGreaterThan(0);
      spy.mockRestore();
    });

    test('should restore panel rect from localStorage', () => {
      const savedRect = { left: 100, top: 80, width: 500, height: 350 };
      jest.spyOn(Storage.prototype, 'getItem').mockReturnValue(JSON.stringify(savedRect));
      // Re-init to pick up the stored rect
      window.WorkflowViewer.destroy();
      setupDOM();
      window.WorkflowViewer.init();
      window.WorkflowViewer.open();
      const panel = document.getElementById('workflow-viewer-panel');
      expect(panel.style.left).toBe('100px');
      expect(panel.style.top).toBe('80px');
      Storage.prototype.getItem.mockRestore();
    });
  });

  describe('View state preservation', () => {
    test('close should save view state without error', () => {
      window.WorkflowViewer.open();
      expect(() => window.WorkflowViewer.close()).not.toThrow();
    });

    test('close and reopen should not throw', () => {
      window.WorkflowViewer.open();
      window.WorkflowViewer.close();
      expect(() => window.WorkflowViewer.open()).not.toThrow();
    });

    test('destroy should clear view states', () => {
      window.WorkflowViewer.open();
      window.WorkflowViewer.close();
      window.WorkflowViewer.destroy();
      // After destroy, opening should not try to restore stale state
      setupDOM();
      expect(() => window.WorkflowViewer.init()).not.toThrow();
    });
  });

  describe('Theme change handling', () => {
    test('should not throw when theme-applied event fires', () => {
      window.WorkflowViewer.open();
      expect(() => {
        window.dispatchEvent(new CustomEvent('theme-applied', { detail: { theme: 'dark' } }));
      }).not.toThrow();
    });

    test('destroy should remove theme-applied listener', () => {
      const spy = jest.spyOn(window, 'removeEventListener');
      window.WorkflowViewer.destroy();
      const themeCall = spy.mock.calls.find(c => c[0] === 'theme-applied');
      expect(themeCall).toBeDefined();
      spy.mockRestore();
    });

    test('should not throw when theme-applied fires while panel is collapsed', () => {
      // Panel starts collapsed; theme change should not crash
      window.WorkflowViewer.close();
      expect(() => {
        window.dispatchEvent(new CustomEvent('theme-applied', { detail: { theme: 'dark' } }));
      }).not.toThrow();
    });

    test('should defer refresh when theme changes while panel is hidden', () => {
      // Close panel, then trigger theme change — should not throw
      window.WorkflowViewer.close();
      window.dispatchEvent(new CustomEvent('theme-applied', { detail: { theme: 'dark' } }));
      // Reopening should not throw (deferred refresh is processed)
      expect(() => window.WorkflowViewer.open()).not.toThrow();
    });
  });

  describe('destroy', () => {
    test('should clean up state without error', () => {
      expect(() => window.WorkflowViewer.destroy()).not.toThrow();
    });

    test('should allow re-initialization after destroy', () => {
      window.WorkflowViewer.destroy();
      setupDOM();
      expect(() => window.WorkflowViewer.init()).not.toThrow();
    });
  });
});

// ── buildGraphData tests via internal access ──────────────────
// Since buildGraphData is a private function inside the IIFE, we test its
// behaviour indirectly through the rendered graph output.
// We also create a separate describe that loads the module and
// inspects the cells created during _doLoadApp.

describe('WorkflowViewer graph structure', () => {
  let insertedVertices;
  let insertedEdges;

  beforeEach(() => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    insertedVertices = [];
    insertedEdges = [];

    // Capture graph construction calls
    window.maxgraph = {
      Graph: jest.fn(function () {
        const g = createMockGraph();
        // Intercept insertVertex/insertEdge
        g.insertVertex = jest.fn(function (parent, id, label, x, y, w, h, style) {
          const cell = {
            id, value: label, geometry: { x, y, width: w, height: h }, style,
            setVisible: jest.fn(function (v) { this._visible = v; }),
            _visible: true,
          };
          insertedVertices.push(cell);
          return cell;
        });
        g.insertEdge = jest.fn(function (parent, id, label, src, tgt, style) {
          const edge = { source: src, target: tgt, style, geometry: { points: null } };
          insertedEdges.push(edge);
          return edge;
        });
        return g;
      }),
      HierarchicalLayout: jest.fn(function () {
        return {
          orientation: 'north', intraCellSpacing: 0, interRankCellSpacing: 0,
          interHierarchySpacing: 0, disableEdgeStyle: false, execute: jest.fn(),
        };
      }),
      Rectangle: jest.fn((x, y, w, h) => ({ x, y, width: w, height: h })),
      Point: jest.fn((x, y) => ({ x, y })),
    };

    setupDOM();

    // Mock fetch to return sample data
    global.fetch = jest.fn();

    loadWorkflowViewer();
    window.WorkflowViewer.init();

    // Simulate panel open
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
    delete global.fetch;
  });

  async function loadAppWithData(data) {
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: async () => data,
    });
    window.WorkflowViewer._doLoadApp(data.app_name);
    // Wait for promise chain
    await new Promise(r => setTimeout(r, 0));
  }

  describe('Minimal app (no tools, no agents)', () => {
    beforeEach(async () => {
      await loadAppWithData(SAMPLE_MINIMAL);
    });

    test('should create 5 flow + side nodes', () => {
      // User Input, System Prompt, Model, Response = 4 flow nodes
      // History = 1 side node (always present)
      expect(insertedVertices.length).toBe(5);
    });

    test('should create flow nodes in correct order', () => {
      const labels = insertedVertices.map(v => v.value);
      // First 4 are flow nodes: Input, Prompt, Model, Response
      expect(labels[0]).toContain('User Input');
      expect(labels[1]).toContain('System Prompt');
      expect(labels[2]).toContain('gpt-4o'); // model name
      expect(labels[3]).toContain('Response');
    });

    test('should always include Message History node', () => {
      const labels = insertedVertices.map(v => v.value);
      expect(labels[4]).toContain('Message History');
    });

    test('should create 3 flow edges + 1 side edge + 1 feedback edge', () => {
      // 3 flow: Input→Prompt, Prompt→Model, Model→Response
      // 1 side: Response→History
      // 1 feedback: History→Input
      expect(insertedEdges.length).toBe(5);
    });

    test('should create 1 feedback edge for a minimal app', () => {
      const feedbackEdges = insertedEdges.filter(e =>
        e.style && e.style.dashed === true && e.style.exitX === 0 && e.style.entryX === 0
      );
      expect(feedbackEdges.length).toBe(1);
    });

    test('should update panel title with app name', () => {
      const titleEl = document.getElementById('workflowViewerLabel');
      expect(titleEl.innerHTML).toContain('Test App');
    });
  });

  describe('Full app (tools, agents, features)', () => {
    beforeEach(async () => {
      await loadAppWithData(SAMPLE_FULL);
    });

    test('should create correct number of nodes', () => {
      // 4 flow: Input, Prompt, Model, Response
      // 1 Tools (side, right of Model)
      // 1 Agent: code_agent (side, right of Model)
      // 1 Features (side, right of Model) — websearch + monadic = 2 enabled
      // 1 Message History (side, left of Response) — always present
      expect(insertedVertices.length).toBe(8);
    });

    test('the box of tools starts closed, with the count of its tools', () => {
      const toolNode = insertedVertices.find(v => v.value.includes('Tools (Always)'));
      expect(toolNode).toBeDefined();
      expect(toolNode.value).toContain('Tools (Always) \u00b7 7');
      expect(toolNode.value).not.toContain('Web Browsing');
      expect(toolNode.expandKey).toBe('tools:always');
    });

    test('a press opens the box of tools, and a press on its heading closes it', () => {
      const opened = pressBox(insertedVertices, 'Tools (Always)');
      expect(opened.value).toContain('Web Browsing');
      expect(opened.value).toContain('File Tools');
      expect(opened.value).toContain('Run Code');
      const closed = pressBox(insertedVertices, 'Tools (Always)');
      expect(closed.value).not.toContain('Web Browsing');
    });

    test('should include Agent node', () => {
      const agentNode = insertedVertices.find(v => v.value.includes('Code Agent'));
      expect(agentNode).toBeDefined();
    });

    test('should include Features node with enabled features only', () => {
      const featNode = insertedVertices.find(v => v.value.includes('Features'));
      expect(featNode).toBeDefined();
      expect(featNode.value).toContain('Websearch');
      expect(featNode.value).toContain('Math');
      expect(featNode.value).not.toContain('Image Generation'); // false = excluded
    });

    test('should include Message History node', () => {
      const histNode = insertedVertices.find(v => v.value.includes('Message History'));
      expect(histNode).toBeDefined();
    });

    test('should display multiple input types', () => {
      const inputNode = insertedVertices.find(v => v.value.includes('User Input'));
      expect(inputNode.value).toContain('Text');
      expect(inputNode.value).toContain('Image');
    });

    test('should display output types in Response', () => {
      const respNode = insertedVertices.find(v => v.value.includes('Response'));
      expect(respNode.value).toContain('Text Output');
      expect(respNode.value).toContain('HTML Output');
    });

    test('should create 1 feedback edge', () => {
      // 3 flow + 4 side (tools, agent, features, history) + 1 feedback = 8
      const feedbackEdges = insertedEdges.filter(e =>
        e.style && e.style.dashed === true && e.style.exitX === 0 && e.style.entryX === 0
      );
      expect(feedbackEdges.length).toBe(1);
    });
  });

  describe('Node sizing', () => {
    beforeEach(async () => {
      await loadAppWithData(SAMPLE_FULL);
    });

    test('flow nodes take the smallest width, 150, where no text is measured', () => {
      const inputNode = insertedVertices.find(v => v.value.includes('User Input'));
      expect(inputNode.geometry.width).toBe(150);
    });

    test('Tools node takes the smallest width, 160, where no text is measured', () => {
      const toolNode = insertedVertices.find(v => v.value.includes('Tools'));
      expect(toolNode.geometry.width).toBe(160);
    });

    test('Feature/History nodes take the smallest width, 140, where no text is measured', () => {
      const featNode = insertedVertices.find(v => v.value.includes('Features'));
      expect(featNode.geometry.width).toBe(140);
      const histNode = insertedVertices.find(v => v.value.includes('Message History'));
      expect(histNode.geometry.width).toBe(140);
    });
  });

  describe('Error handling', () => {
    async function failedWith(response) {
      if (response instanceof Error) global.fetch.mockRejectedValueOnce(response);
      else global.fetch.mockResolvedValueOnce(response);
      window.WorkflowViewer._doLoadApp('BadApp');
      await new Promise(r => setTimeout(r, 0));
      return document.getElementById('workflow-viewer-container');
    }

    test('says the workflow could not be shown when the fetch fails, without the error text', async () => {
      const container = await failedWith(new Error('Network error'));
      expect(container.textContent).toContain('could not be shown');
      expect(container.textContent).not.toContain('Network error');
    });

    test('says so for a response that is not OK', async () => {
      const container = await failedWith({ ok: false, status: 404 });
      expect(container.textContent).toContain('could not be shown');
      expect(container.textContent).not.toContain('404');
    });

    test('shows no markup or text the server gave as the error', async () => {
      const container = await failedWith({ ok: true, json: async () => ({ error: '<img src=x onerror=alert(1)>App not found' }) });
      expect(container.textContent).toContain('could not be shown');
      expect(container.querySelector('img')).toBeNull();
      expect(container.textContent).not.toContain('App not found');
    });
  });

  describe('Model node', () => {
    afterEach(() => { delete window.params; });

    test('names the model chosen in the settings when it is one of the app\'s', async () => {
      window.params = { model: 'gpt-4o-mini' };
      await loadAppWithData(SAMPLE_FULL);
      expect(insertedVertices.some(v => v.value.includes('gpt-4o-mini'))).toBe(true);
    });

    test('names the app\'s first model when the one chosen is not the app\'s', async () => {
      window.params = { model: 'another-model' };
      await loadAppWithData(SAMPLE_FULL);
      expect(insertedVertices.some(v => v.value.includes('another-model'))).toBe(false);
      expect(insertedVertices.some(v => v.value.includes('gpt-4o'))).toBe(true);
    });
  });

  describe('The settings as they stand', () => {
    function control(html) {
      document.body.insertAdjacentHTML('beforeend', html);
    }
    const labelOf = (text) => [...insertedVertices].reverse().find(v => v.value.includes(text));

    test('a behavior the user can choose is a box joined to the system prompt', async () => {
      control('<select id="behavior"><option value="">None</option><option value="iteration" selected>x</option></select>');
      await loadAppWithData(SAMPLE_MINIMAL);
      const box = labelOf('Behavior: Iteration');
      expect(box.value).toContain('can be chosen');
      expect(box.value).toContain('Write Section');
      expect(insertedEdges.some(e => e.target === box && e.source.value.includes('System Prompt'))).toBe(true);
    });

    test('a behavior fixed by the app is shown as such, none included', async () => {
      control('<select id="behavior" disabled><option value="" selected>x</option></select>');
      await loadAppWithData(SAMPLE_MINIMAL);
      expect(labelOf('Behavior: None').value).toContain('fixed by the app');
      expect(labelOf('Behavior: None').value).not.toContain('Write Section');
    });

    test('the model shows the effort and the thinking display chosen, and a change draws them again', async () => {
      control('<select id="reasoning-effort"><option selected>low</option><option>high</option></select>' +
              '<input type="checkbox" id="show-thinking" checked>');
      await loadAppWithData(SAMPLE_MINIMAL);
      expect(labelOf('gpt-4o').value).toContain('reasoning: low');
      expect(labelOf('gpt-4o').value).toContain('thinking: shown');

      window.WorkflowViewer.setDisplayMode('floating');
      const effort = document.getElementById('reasoning-effort');
      effort.value = 'high';
      effort.dispatchEvent(new Event('change', { bubbles: true }));
      expect(labelOf('gpt-4o').value).toContain('reasoning: high');
    });

    test('a change made while the viewer is hidden is drawn when it is next shown', async () => {
      control('<select id="behavior"><option value="" selected>x</option><option value="iteration">y</option></select>');
      const shown = async (label) => {
        for (let i = 0; i < 100 && !labelOf(label); i += 1) await new Promise(r => setTimeout(r, 20));
        return labelOf(label);
      };
      global.fetch.mockResolvedValue({ ok: true, json: async () => SAMPLE_MINIMAL });
      window.WorkflowViewer.setDisplayMode('hidden');
      window.WorkflowViewer.setDisplayMode('floating');
      expect(await shown('Behavior: None')).toBeDefined();
      window.WorkflowViewer.setDisplayMode('hidden');
      const behavior = document.getElementById('behavior');
      behavior.value = 'iteration';
      behavior.dispatchEvent(new Event('change', { bubbles: true }));
      expect(labelOf('Behavior: Iteration')).toBeUndefined();
      window.WorkflowViewer.setDisplayMode('floating');
      expect(await shown('Behavior: Iteration')).toBeDefined();
    });

    test('a chat that hides words has no behavior', async () => {
      control('<select id="behavior"><option value="iteration" selected>x</option></select>');
      document.body.classList.add('chat-tainted');
      await loadAppWithData(SAMPLE_MINIMAL);
      document.body.classList.remove('chat-tainted');
      expect(labelOf('Behavior')).toBeUndefined();
    });

    test('the tool a behavior writes with is counted only while one is chosen', async () => {
      control('<select id="behavior"><option value="" selected>x</option><option value="iteration">y</option></select>');
      await loadAppWithData(Object.assign({}, SAMPLE_MINIMAL, {
        tools: [{ name: 'write_section', visibility: 'always' }, { name: 'other_tool', visibility: 'always' }],
        shared_tool_groups: [{ name: 'documents', visibility: 'always', tool_names: ['write_section'] }]
      }));
      expect(labelOf('Tools (Always)').value).toContain('\u00b7 1');
      window.WorkflowViewer.setDisplayMode('floating');
      const behavior = document.getElementById('behavior');
      behavior.value = 'iteration';
      behavior.dispatchEvent(new Event('change', { bubbles: true }));
      expect(labelOf('Tools (Always)').value).toContain('\u00b7 2');
    });

    test('no effort is shown for a model that has none to choose', async () => {
      control('<select id="reasoning-effort" disabled><option selected>N/A</option></select>');
      await loadAppWithData(SAMPLE_MINIMAL);
      expect(labelOf('gpt-4o').value).not.toContain('reasoning');
    });

    describe('the additional system prompt', () => {
      let text;
      const write = (value) => {
        text = value;
        document.dispatchEvent(new CustomEvent('own-instructions-change'));
      };
      beforeEach(() => { text = ''; window.OwnInstructions = { value: () => text }; });
      afterEach(() => { delete window.OwnInstructions; });

      test('is listed while there is one, without its words', async () => {
        await loadAppWithData(SAMPLE_MINIMAL);
        expect(labelOf('System Prompt').value).not.toContain('Additional system prompt');
        window.WorkflowViewer.setDisplayMode('floating');
        write('Answer in rhyme.');
        expect(labelOf('System Prompt').value).toContain('Additional system prompt');
        expect(labelOf('System Prompt').value).not.toContain('rhyme');
        write('');
        expect(labelOf('System Prompt').value).not.toContain('Additional system prompt');
      });

      test('does not draw the diagram again for each character', async () => {
        await loadAppWithData(SAMPLE_MINIMAL);
        window.WorkflowViewer.setDisplayMode('floating');
        write('A');
        const drawn = insertedVertices.length;
        write('An');
        expect(insertedVertices.length).toBe(drawn);
      });
    });

    test('no thinking display is shown for a model that has none to choose', async () => {
      control('<input type="checkbox" id="show-thinking" disabled>');
      await loadAppWithData(SAMPLE_MINIMAL);
      expect(labelOf('gpt-4o').value).not.toContain('thinking');
    });
  });

  // Runtime-aware features: the Workflow Viewer reads window.params at
  // render time, so STT/TTS nodes and the Expressive Speech entry reflect
  // the user's live settings, not just the MDSL-declared defaults.
  describe('Runtime-aware STT/TTS + Expressive Speech', () => {
    // Provide a minimal TtsTagSanitizer mock matching the real API shape.
    // familyFor returns the canonical family key; tagAware is true for
    // the inline-marker families; openai-instruction is a separate family.
    function installSanitizerMock() {
      window.TtsTagSanitizer = {
        familyFor: function (provider) {
          const key = String(provider || '').toLowerCase();
          if (key === 'grok' || key.startsWith('xai')) return 'xai';
          if (key === 'elevenlabs-v3' || key === 'eleven_v3') return 'elevenlabs-v3';
          if (key.startsWith('elevenlabs')) return 'elevenlabs';
          if (key.startsWith('gemini')) return 'gemini';
          if (key === 'openai-tts-4o') return 'openai-instruction';
          if (key.startsWith('openai') || key.startsWith('tts-')) return 'openai';
          return key;
        },
        tagAware: function (provider) {
          const fam = this.familyFor(provider);
          return ['xai', 'elevenlabs-v3', 'gemini'].indexOf(fam) >= 0;
        }
      };
    }

    afterEach(() => {
      delete window.params;
      delete window.TtsTagSanitizer;
    });

    test('auto_speech off → no STT or TTS nodes', async () => {
      window.params = { auto_speech: false };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_MINIMAL);
      const stt = insertedVertices.find(v => v.value.includes('Speech Input'));
      const tts = insertedVertices.find(v => v.value.includes('Speech Output'));
      expect(stt).toBeUndefined();
      expect(tts).toBeUndefined();
    });

    test('auto_speech on → STT node before User Input', async () => {
      window.params = { auto_speech: true, stt_model: 'whisper-1' };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_MINIMAL);
      const sttIdx = insertedVertices.findIndex(v => v.value.includes('Speech Input'));
      const inputIdx = insertedVertices.findIndex(v => v.value.includes('User Input'));
      expect(sttIdx).toBeGreaterThanOrEqual(0);
      expect(sttIdx).toBeLessThan(inputIdx);
      // STT body shows the current stt_model label
      expect(insertedVertices[sttIdx].value).toContain('whisper-1');
    });

    test('auto_speech on → TTS node after Response with provider + voice', async () => {
      window.params = {
        auto_speech: true,
        tts_provider: 'openai-tts-4o',
        tts_voice: 'coral'
      };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_MINIMAL);
      const ttsIdx = insertedVertices.findIndex(v => v.value.includes('Speech Output'));
      const respIdx = insertedVertices.findIndex(v => v.value.includes('Response'));
      expect(ttsIdx).toBeGreaterThanOrEqual(0);
      expect(ttsIdx).toBeGreaterThan(respIdx);
      expect(insertedVertices[ttsIdx].value).toContain('openai-tts-4o');
      expect(insertedVertices[ttsIdx].value).toContain('coral');
    });

    test('auto_speech on + openai-tts-4o → Features includes Expressive Speech', async () => {
      window.params = { auto_speech: true, tts_provider: 'openai-tts-4o' };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_FULL);
      const featNode = insertedVertices.find(v => v.value.includes('Features'));
      expect(featNode).toBeDefined();
      expect(featNode.value).toContain('Expressive Speech');
    });

    test('auto_speech on + xAI Grok → Features includes Expressive Speech (tag-aware family)', async () => {
      window.params = { auto_speech: true, tts_provider: 'grok' };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_FULL);
      const featNode = insertedVertices.find(v => v.value.includes('Features'));
      expect(featNode.value).toContain('Expressive Speech');
    });

    test('auto_speech on + webspeech → Features does NOT include Expressive Speech', async () => {
      window.params = { auto_speech: true, tts_provider: 'webspeech' };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_FULL);
      const featNode = insertedVertices.find(v => v.value.includes('Features'));
      expect(featNode).toBeDefined();
      expect(featNode.value).not.toContain('Expressive Speech');
    });

    test('auto_speech off + openai-tts-4o → no Expressive Speech (auto_speech gates everything)', async () => {
      window.params = { auto_speech: false, tts_provider: 'openai-tts-4o' };
      installSanitizerMock();
      await loadAppWithData(SAMPLE_FULL);
      const featNode = insertedVertices.find(v => v.value.includes('Features'));
      if (featNode) expect(featNode.value).not.toContain('Expressive Speech');
    });

    test('refresh() is exposed and safely no-ops when viewer closed', () => {
      expect(typeof window.WorkflowViewer.refresh).toBe('function');
      // When closed / no data, refresh must not throw.
      expect(() => window.WorkflowViewer.refresh()).not.toThrow();
    });
  });
});

describe('WorkflowViewer label generation', () => {
  // Test the HTML label structure by examining inserted vertex values

  let insertedVertices;

  beforeEach(async () => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    insertedVertices = [];

    window.maxgraph = {
      Graph: jest.fn(function () {
        const g = createMockGraph();
        g.insertVertex = jest.fn(function (parent, id, label, x, y, w, h, style) {
          const cell = {
            id, value: label, geometry: { x, y, width: w, height: h }, style,
            setVisible: jest.fn(), _visible: true,
          };
          insertedVertices.push(cell);
          return cell;
        });
        g.insertEdge = jest.fn(() => ({ geometry: { points: null } }));
        return g;
      }),
      HierarchicalLayout: jest.fn(() => ({
        orientation: 'north', intraCellSpacing: 0, interRankCellSpacing: 0,
        interHierarchySpacing: 0, disableEdgeStyle: false, execute: jest.fn(),
      })),
      Rectangle: jest.fn((x, y, w, h) => ({ x, y, width: w, height: h })),
      Point: jest.fn((x, y) => ({ x, y })),
    };

    setupDOM();
    global.fetch = jest.fn();

    loadWorkflowViewer();
    window.WorkflowViewer.init();
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
    delete global.fetch;
  });

  test('System Prompt collapsed should show expand indicator', async () => {
    global.fetch.mockResolvedValueOnce({
      ok: true, json: async () => SAMPLE_MINIMAL,
    });
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));
    const promptNode = insertedVertices.find(v => v.value.includes('System Prompt'));
    // Should have right-pointing triangle for expandable
    expect(promptNode.value).toContain('\u25b8'); // ▸
    expect(promptNode.expandKey).toBe('prompt');
  });

  test('Tool group names should be Title Case with underscores replaced', async () => {
    global.fetch.mockResolvedValueOnce({
      ok: true, json: async () => SAMPLE_FULL,
    });
    window.WorkflowViewer._doLoadApp('ResearchAssistant');
    await new Promise(r => setTimeout(r, 0));
    const toolNode = pressBox(insertedVertices, 'Tools (Always)');
    expect(toolNode.value).toContain('Web Browsing');
    expect(toolNode.value).toContain('File Tools');
    // Should NOT contain underscored versions
    expect(toolNode.value).not.toContain('web_browsing');
    expect(toolNode.value).not.toContain('file_tools');
  });

  test('HTML labels should use div-based layout', async () => {
    global.fetch.mockResolvedValueOnce({
      ok: true, json: async () => SAMPLE_MINIMAL,
    });
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));
    const inputNode = insertedVertices.find(v => v.value.includes('User Input'));
    expect(inputNode.value).toContain('<div');
    expect(inputNode.value).toContain('<b>');
  });

  test('Message History node should always be present', async () => {
    global.fetch.mockResolvedValueOnce({
      ok: true, json: async () => SAMPLE_MINIMAL,
    });
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));
    const histNode = insertedVertices.find(v => v.value.includes('Message History'));
    expect(histNode).toBeDefined();
  });

  test('titleCase should handle acronyms (PDF, HTML) correctly', async () => {
    const pdfData = {
      ...SAMPLE_MINIMAL,
      input_types: ['text', 'pdf'],
      output_types: ['html'],
    };
    global.fetch.mockResolvedValueOnce({
      ok: true, json: async () => pdfData,
    });
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));
    const inputNode = insertedVertices.find(v => v.value.includes('User Input'));
    expect(inputNode.value).toContain('PDF');
    expect(inputNode.value).not.toContain('Pdf');
    const respNode = insertedVertices.find(v => v.value.includes('Response'));
    expect(respNode.value).toContain('HTML Output');
    expect(respNode.value).not.toContain('Html');
  });

  test('HTML should escape special characters', async () => {
    const xssData = {
      ...SAMPLE_MINIMAL,
      system_prompt: '<script>alert("xss")</script>',
    };
    global.fetch.mockResolvedValueOnce({
      ok: true, json: async () => xssData,
    });
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));
    // The prompt is collapsed by default, so the raw text isn't in label.
    // But escHtml is used internally — verify no raw script tags appear
    const allLabels = insertedVertices.map(v => v.value).join('');
    expect(allLabels).not.toContain('<script>');
  });
});

// ── exportSvg tests ───────────────────────────────────────────

describe('WorkflowViewer.exportSvg', () => {
  // Custom XMLSerializer that properly serializes SVG with attributes
  const OriginalXMLSerializer = global.XMLSerializer;

  function MockXMLSerializer() {}
  MockXMLSerializer.prototype.serializeToString = function(node) {
    // Build a proper SVG string that includes attributes
    let attrs = '';
    if (node.attributes) {
      for (let i = 0; i < node.attributes.length; i++) {
        const a = node.attributes[i];
        attrs += ` ${a.name}="${a.value}"`;
      }
    }
    let inner = '';
    if (node.childNodes) {
      for (let i = 0; i < node.childNodes.length; i++) {
        const child = node.childNodes[i];
        if (child.nodeType === 1) { // Element
          inner += this.serializeToString(child);
        } else if (child.nodeType === 3) { // Text
          inner += child.textContent;
        }
      }
    }
    const tag = node.tagName || node.nodeName || 'unknown';
    return `<${tag}${attrs}>${inner}</${tag}>`;
  };

  beforeEach(() => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    global.XMLSerializer = MockXMLSerializer;
    setupMaxgraphMock();
    setupDOM();
    loadWorkflowViewer();
    window.WorkflowViewer.init();
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
    if (OriginalXMLSerializer) global.XMLSerializer = OriginalXMLSerializer;
    else delete global.XMLSerializer;
  });

  // Helper: load an app and inject mock SVG into the container
  async function loadAndInjectSvg() {
    global.fetch = jest.fn().mockResolvedValueOnce({
      ok: true, json: async () => SAMPLE_MINIMAL,
    });
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));

    const container = document.getElementById('workflow-viewer-container');
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg.setAttribute('width', '400');
    svg.setAttribute('height', '600');
    container.appendChild(svg);
  }

  test('should return null when no graph is loaded', () => {
    expect(window.WorkflowViewer.exportSvg()).toBeNull();
  });

  test('should return null when container has no SVG element', () => {
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
    expect(window.WorkflowViewer.exportSvg()).toBeNull();
  });

  test('should return SVG string with viewBox when graph is loaded', async () => {
    await loadAndInjectSvg();
    const result = window.WorkflowViewer.exportSvg();
    expect(result).not.toBeNull();
    expect(result).toContain('<svg');
    expect(result).toContain('viewBox');
    delete global.fetch;
  });

  test('should include XML declaration', async () => {
    await loadAndInjectSvg();
    const result = window.WorkflowViewer.exportSvg();
    expect(result).toMatch(/^<\?xml version="1\.0" encoding="UTF-8"\?>/);
    delete global.fetch;
  });

  test('should embed font CSS in style element', async () => {
    await loadAndInjectSvg();
    const result = window.WorkflowViewer.exportSvg();
    expect(result).toContain('<style');
    expect(result).toContain('font-family');
    expect(result).not.toContain('@import');
    expect(result).not.toContain('fonts.googleapis.com');
    delete global.fetch;
  });

  test('should accept width and padding options', async () => {
    await loadAndInjectSvg();
    const result = window.WorkflowViewer.exportSvg({ width: 1200, padding: 50 });
    expect(result).not.toBeNull();
    expect(result).toContain('width="1200"');
    delete global.fetch;
  });

  test('exportSvg should be a public method', () => {
    expect(typeof window.WorkflowViewer.exportSvg).toBe('function');
  });

  describe('the name of the saved file', () => {
    async function savedName(names) {
      global.fetch = jest.fn().mockResolvedValueOnce({
        ok: true, json: async () => Object.assign({}, SAMPLE_MINIMAL, names),
      });
      document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
      window.WorkflowViewer._doLoadApp('TestApp');
      await new Promise(r => setTimeout(r, 0));
      const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      document.getElementById('workflow-viewer-container').appendChild(svg);
      global.URL.createObjectURL = jest.fn(() => 'blob:x');
      global.URL.revokeObjectURL = jest.fn();
      let name = null;
      const click = jest.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function () { name = this.download; });
      try {
        window.WorkflowViewer.downloadSvg();
      } finally {
        click.mockRestore();
        delete global.fetch;
      }
      return name;
    }

    test('comes from the display name', async () => {
      expect(await savedName({ display_name: 'Music Generator', app_name: 'MusicGeneratorOpenAI' })).toBe('workflow-music-generator.svg');
    });

    test('comes from the app name when the display name has no ASCII letters', async () => {
      expect(await savedName({ display_name: '音楽の生成', app_name: 'MusicGeneratorOpenAI' })).toBe('workflow-musicgeneratoropenai.svg');
    });
  });
});

// ── setStage / clearHighlights tests ────────────────────────

describe('WorkflowViewer real-time highlighting', () => {
  beforeEach(() => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    setupMaxgraphMock();
    setupDOM();
    loadWorkflowViewer();
    window.WorkflowViewer.init();
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
  });

  test('setStage should be a public method', () => {
    expect(typeof window.WorkflowViewer.setStage).toBe('function');
  });

  test('clearHighlights should be a public method', () => {
    expect(typeof window.WorkflowViewer.clearHighlights).toBe('function');
  });

  test('setStage should not throw when panel is collapsed', () => {
    // Panel starts collapsed by default
    expect(() => window.WorkflowViewer.setStage('input')).not.toThrow();
    expect(() => window.WorkflowViewer.setStage('model')).not.toThrow();
    expect(() => window.WorkflowViewer.setStage('tools')).not.toThrow();
    expect(() => window.WorkflowViewer.setStage('response')).not.toThrow();
    expect(() => window.WorkflowViewer.setStage('done')).not.toThrow();
  });

  test('setStage should not throw when panel is open but no graph loaded', () => {
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
    expect(() => window.WorkflowViewer.setStage('input')).not.toThrow();
    expect(() => window.WorkflowViewer.setStage('done')).not.toThrow();
  });

  test('clearHighlights should not throw when no graph loaded', () => {
    expect(() => window.WorkflowViewer.clearHighlights()).not.toThrow();
  });

  test('setStage should accept all valid stage names without error', () => {
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
    const stages = ['input', 'prompt', 'model', 'tools', 'response', 'done'];
    stages.forEach(function (stage) {
      expect(() => window.WorkflowViewer.setStage(stage)).not.toThrow();
    });
  });

  test('setStage should handle unknown stage gracefully', () => {
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
    expect(() => window.WorkflowViewer.setStage('unknown_stage')).not.toThrow();
  });
});

describe('WorkflowViewer highlighting with loaded graph', () => {
  let mockGraphInstance;

  beforeEach(async () => {
    delete window.WorkflowViewer;
    delete window.maxgraph;

    // Create a mock graph that tracks getView().getState() calls
    const mockChildren = [];
    mockGraphInstance = null;

    window.maxgraph = {
      Graph: jest.fn(function () {
        const g = createMockGraph();

        // Override getDefaultParent to return object with children array
        g.getDefaultParent = jest.fn(() => ({ children: mockChildren }));

        // Track insertVertex to populate children
        const origInsertVertex = g.insertVertex;
        g.insertVertex = jest.fn(function (parent, id, label, x, y, w, h, style) {
          const cell = origInsertVertex(parent, id, label, x, y, w, h, style);
          mockChildren.push(cell);
          return cell;
        });

        const origInsertEdge = g.insertEdge;
        g.insertEdge = jest.fn(function (parent, id, label, src, tgt, style) {
          const edge = origInsertEdge(parent, id, label, src, tgt, style);
          mockChildren.push(edge);
          return edge;
        });

        mockGraphInstance = g;
        return g;
      }),
      HierarchicalLayout: jest.fn(() => ({
        orientation: 'north', intraCellSpacing: 0, interRankCellSpacing: 0,
        interHierarchySpacing: 0, disableEdgeStyle: false, execute: jest.fn(),
      })),
      Rectangle: jest.fn((x, y, w, h) => ({ x, y, width: w, height: h })),
      Point: jest.fn((x, y) => ({ x, y })),
    };

    setupDOM();
    global.fetch = jest.fn();
    loadWorkflowViewer();
    window.WorkflowViewer.init();

    // Open panel and load app
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
    global.fetch.mockResolvedValueOnce({
      ok: true,
      json: async () => SAMPLE_FULL,
    });
    window.WorkflowViewer._doLoadApp('ResearchAssistant');
    await new Promise(r => setTimeout(r, 0));
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
    delete global.fetch;
  });

  test('setStage should not throw after graph is loaded', () => {
    expect(() => window.WorkflowViewer.setStage('model')).not.toThrow();
  });

  test('setStage(done) should not throw after graph is loaded', () => {
    window.WorkflowViewer.setStage('model');
    expect(() => window.WorkflowViewer.setStage('done')).not.toThrow();
  });

  test('clearHighlights should not throw after graph is loaded', () => {
    window.WorkflowViewer.setStage('tools');
    expect(() => window.WorkflowViewer.clearHighlights()).not.toThrow();
  });

  test('sequential stage transitions should not throw', () => {
    const sequence = ['input', 'model', 'tools', 'response', 'done'];
    sequence.forEach(function (stage) {
      expect(() => window.WorkflowViewer.setStage(stage)).not.toThrow();
    });
  });

  test('rapid stage changes should not throw', () => {
    expect(() => {
      for (let i = 0; i < 20; i++) {
        window.WorkflowViewer.setStage('model');
        window.WorkflowViewer.setStage('tools');
        window.WorkflowViewer.setStage('done');
      }
    }).not.toThrow();
  });

  // ── Error stage tests (Task B) ──────────────────────────────

  test('setStage(error) should not throw', () => {
    expect(() => window.WorkflowViewer.setStage('error')).not.toThrow();
  });

  test('setStage(error) → setStage(done) should clear highlights', () => {
    window.WorkflowViewer.setStage('error');
    expect(() => window.WorkflowViewer.setStage('done')).not.toThrow();
  });

  // ── setActiveTool tests (Task A) ────────────────────────────

  test('setActiveTool should be a public method', () => {
    expect(typeof window.WorkflowViewer.setActiveTool).toBe('function');
  });

  test('setActiveTool should not throw with a tool name', () => {
    expect(() => window.WorkflowViewer.setActiveTool('fetch_web_content')).not.toThrow();
  });

  test('setActiveTool should not throw with null', () => {
    expect(() => window.WorkflowViewer.setActiveTool(null)).not.toThrow();
  });
});

// ── PTD lock icon tests (Task C) ──────────────────────────────

describe('WorkflowViewer PTD lock icons', () => {
  let insertedVertices;

  beforeEach(async () => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    insertedVertices = [];

    window.maxgraph = {
      Graph: jest.fn(function () {
        const g = createMockGraph();
        g.insertVertex = jest.fn(function (parent, id, label, x, y, w, h, style) {
          const cell = {
            id, value: label, geometry: { x, y, width: w, height: h }, style,
            setVisible: jest.fn(), _visible: true,
          };
          insertedVertices.push(cell);
          return cell;
        });
        g.insertEdge = jest.fn(() => ({ geometry: { points: null } }));
        return g;
      }),
      HierarchicalLayout: jest.fn(() => ({
        orientation: 'north', intraCellSpacing: 0, interRankCellSpacing: 0,
        interHierarchySpacing: 0, disableEdgeStyle: false, execute: jest.fn(),
      })),
      Rectangle: jest.fn((x, y, w, h) => ({ x, y, width: w, height: h })),
      Point: jest.fn((x, y) => ({ x, y })),
    };

    setupDOM();
    global.fetch = jest.fn();
    loadWorkflowViewer();
    window.WorkflowViewer.init();
    document.getElementById('workflow-viewer-panel').classList.remove('wv-panel-collapsed');
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
    delete global.fetch;
  });

  async function load(data) {
    global.fetch.mockResolvedValueOnce({ ok: true, json: async () => data });
    window.WorkflowViewer._doLoadApp('TestApp');
    await new Promise(r => setTimeout(r, 0));
  }

  test('a conditional tool is drawn in the box of conditional tools', async () => {
    await load({
      ...SAMPLE_MINIMAL,
      tools: [
        { name: 'always_tool', visibility: 'always' },
        { name: 'locked_tool', visibility: 'conditional' },
      ],
      shared_tool_groups: [],
    });
    const always = pressBox(insertedVertices, 'Tools (Always)');
    const conditional = pressBox(insertedVertices, 'Tools (Conditional)');
    expect(always.value).toContain('Always Tool');
    expect(always.value).not.toContain('Locked Tool');
    expect(conditional.value).toContain('Locked Tool');
    expect(conditional.value).not.toContain('Always Tool');
  });

  test('an app whose tools are all always available has no box of conditional tools', async () => {
    await load({
      ...SAMPLE_MINIMAL,
      tools: [{ name: 'always_tool', visibility: 'always' }],
      shared_tool_groups: [],
    });
    expect(insertedVertices.find(v => v.value.includes('Tools (Always)'))).toBeDefined();
    expect(insertedVertices.find(v => v.value.includes('Tools (Conditional)'))).toBeUndefined();
  });

  test('a conditional group is drawn in the box of conditional tools, counted by its tools', async () => {
    await load({
      ...SAMPLE_MINIMAL,
      tools: [],
      shared_tool_groups: [
        { name: 'locked_group', tool_names: ['tool_a', 'tool_b'], visibility: 'conditional' },
        { name: 'open_group', tool_names: ['tool_c'], visibility: 'always' },
      ],
    });
    expect(insertedVertices.find(v => v.value.includes('Tools (Conditional) \u00b7 2'))).toBeDefined();
    expect(insertedVertices.find(v => v.value.includes('Tools (Always) \u00b7 1'))).toBeDefined();
    const conditional = pressBox(insertedVertices, 'Tools (Conditional)');
    expect(conditional.value).toContain('Locked Group');
    expect(conditional.value).not.toContain('Open Group');
  });

  test('a conditional group with an unlocked tool carries the open lock', async () => {
    await load({
      ...SAMPLE_MINIMAL,
      tools: [],
      unlocked_tools: ['tool_a'],
      shared_tool_groups: [
        { name: 'locked_group', tool_names: ['tool_a', 'tool_b'], visibility: 'conditional' },
        { name: 'other_group', tool_names: ['tool_c'], visibility: 'conditional' },
      ],
    });
    const lines = pressBox(insertedVertices, 'Tools (Conditional)').value.split('</div>');
    expect(lines.find(l => l.includes('Locked Group'))).toContain('\uD83D\uDD13');
    expect(lines.find(l => l.includes('Other Group'))).not.toContain('\uD83D\uDD13');
    const listed = pressBox(insertedVertices, 'Tools (Conditional)', 0).value.split('</div>');
    expect(listed.find(l => l.includes('Tool A'))).toContain('\u2713');
    expect(listed.find(l => l.includes('Tool B'))).not.toContain('\u2713');
  });
});

// ── setActiveTool when panel is collapsed ─────────────────────

describe('WorkflowViewer setActiveTool edge cases', () => {
  beforeEach(() => {
    delete window.WorkflowViewer;
    delete window.maxgraph;
    setupMaxgraphMock();
    setupDOM();
    loadWorkflowViewer();
    window.WorkflowViewer.init();
  });

  afterEach(() => {
    if (window.WorkflowViewer) window.WorkflowViewer.destroy();
    document.body.innerHTML = '';
  });

  test('setActiveTool should not throw when panel is collapsed', () => {
    // Panel starts collapsed
    expect(() => window.WorkflowViewer.setActiveTool('some_tool')).not.toThrow();
  });

  test('setActiveTool should not throw with null when panel is collapsed', () => {
    expect(() => window.WorkflowViewer.setActiveTool(null)).not.toThrow();
  });

  test('setStage(error) should not throw when panel is collapsed', () => {
    expect(() => window.WorkflowViewer.setStage('error')).not.toThrow();
  });
});
