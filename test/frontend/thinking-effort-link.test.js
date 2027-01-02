/**
 * @jest-environment jsdom
 */

/**
 * Show Thinking ⇄ Reasoning Effort link
 * (docker/services/ruby/public/js/monadic/thinking-effort-link.js).
 *
 * Models whose reasoning_effort enumeration includes "none" (OpenAI gpt-5.x
 * family) produce no reasoning while effort is "none", so turning Show
 * Thinking ON in that state would silently display nothing. The link bumps
 * the effort to the model's lowest thinking level exactly then — and only
 * then. Turning the toggle OFF must never touch the effort (reasoning
 * affects answer quality, not just display).
 */

const path = require('path');
const MODULE_PATH = path.resolve(
  __dirname,
  '../../docker/services/ruby/public/js/monadic/thinking-effort-link.js'
);

describe('effortBumpForThinking (pure decision)', () => {
  let mod;

  beforeEach(() => {
    jest.resetModules();
    delete window.ThinkingEffortLink;
    mod = require(MODULE_PATH);
  });

  it('bumps "none" to the first non-none option of the model spec', () => {
    const spec = { reasoning_effort: [['none', 'low', 'medium', 'high'], 'none'] };
    expect(mod.effortBumpForThinking(spec, 'none')).toBe('low');
  });

  it('respects the spec order (e.g. ["none","high"] bumps to "high")', () => {
    const spec = { reasoning_effort: [['none', 'high'], 'none'] };
    expect(mod.effortBumpForThinking(spec, 'none')).toBe('high');
  });

  it('returns null when the current effort is already a thinking level', () => {
    const spec = { reasoning_effort: [['none', 'low', 'high'], 'none'] };
    expect(mod.effortBumpForThinking(spec, 'medium')).toBeNull();
  });

  it('returns null when the enumeration has no "none" (model always thinks)', () => {
    const spec = { reasoning_effort: [['low', 'medium', 'high'], 'low'] };
    expect(mod.effortBumpForThinking(spec, 'low')).toBeNull();
  });

  it('returns null for models without reasoning_effort', () => {
    expect(mod.effortBumpForThinking({ supports_thinking: true }, 'none')).toBeNull();
    expect(mod.effortBumpForThinking(undefined, 'none')).toBeNull();
  });
});

describe('wireShowThinkingEffortLink (DOM behavior)', () => {
  let mod;

  beforeEach(() => {
    document.body.innerHTML = `
      <div id="thinking-display-container"><input type="checkbox" id="show-thinking"></div>
      <select id="model">
        <option value="gpt-5.4" selected>gpt-5.4</option>
      </select>
      <select id="reasoning-effort">
        <option value="none" selected>none</option>
        <option value="low">low</option>
        <option value="high">high</option>
      </select>
    `;
    window.modelSpec = {
      'gpt-5.4': { reasoning_effort: [['none', 'low', 'medium', 'high', 'xhigh'], 'none'] }
    };
    jest.resetModules();
    delete window.ThinkingEffortLink;
    window.params = {};
    mod = require(MODULE_PATH);
    mod.wireShowThinkingEffortLink();
  });

  afterEach(() => {
    document.body.innerHTML = '';
    delete window.modelSpec;
    delete window.ThinkingEffortLink;
  });

  function toggleShowThinking(checked) {
    const cb = document.getElementById('show-thinking');
    cb.checked = checked;
    cb.dispatchEvent(new Event('change', { bubbles: true }));
  }

  it('bumps effort none→low when Show Thinking turns ON', () => {
    toggleShowThinking(true);
    expect(document.getElementById('reasoning-effort').value).toBe('low');
  });

  it('fires a change event on the effort select so params update downstream', () => {
    const handler = jest.fn();
    document.getElementById('reasoning-effort').addEventListener('change', handler);
    toggleShowThinking(true);
    expect(handler).toHaveBeenCalledTimes(1);
  });

  it('leaves a non-none effort untouched when turning ON', () => {
    document.getElementById('reasoning-effort').value = 'high';
    toggleShowThinking(true);
    expect(document.getElementById('reasoning-effort').value).toBe('high');
  });

  it('never touches the effort when turning OFF', () => {
    document.getElementById('reasoning-effort').value = 'none';
    toggleShowThinking(false);
    expect(document.getElementById('reasoning-effort').value).toBe('none');
  });

  it('is a no-op for models whose enumeration lacks "none"', () => {
    window.modelSpec['gpt-5.4'] = { reasoning_effort: [['low', 'medium', 'high'], 'low'] };
    document.getElementById('reasoning-effort').value = 'low';
    toggleShowThinking(true);
    expect(document.getElementById('reasoning-effort').value).toBe('low');
  });

  it('wiring is idempotent (no double bump-dispatch)', () => {
    mod.wireShowThinkingEffortLink();
    const handler = jest.fn();
    document.getElementById('reasoning-effort').addEventListener('change', handler);
    toggleShowThinking(true);
    expect(handler).toHaveBeenCalledTimes(1);
  });

  it('unchecks Show Thinking when the effort is set to "none" (reverse link)', () => {
    const cb = document.getElementById('show-thinking');
    cb.checked = true;
    const effortEl = document.getElementById('reasoning-effort');
    effortEl.value = 'none';
    effortEl.dispatchEvent(new Event('change', { bubbles: true }));
    expect(cb.checked).toBe(false);
  });

  it.each([[undefined, true], [true, true], [false, false]])('takes the toggle back as wanted (%s) when the effort is raised', (wanted, checked) => {
    window.params.show_thinking = wanted;
    const effortEl = document.getElementById('reasoning-effort');
    ['none', 'high'].forEach((effort) => {
      effortEl.value = effort;
      effortEl.dispatchEvent(new Event('change', { bubbles: true }));
    });
    expect(document.getElementById('show-thinking').checked).toBe(checked);
    expect(window.params.show_thinking).toBe(wanted);
  });

  it('tells the server what was chosen once, with the effort that goes with it', () => {
    const told = [];
    const effortEl = document.getElementById('reasoning-effort');
    window.broadcastParamsUpdate = (reason) => told.push([reason, window.params.show_thinking, effortEl.value]);
    effortEl.addEventListener('change', () => window.broadcastParamsUpdate('reasoning_effort_change'));
    toggleShowThinking(false);
    toggleShowThinking(true);
    delete window.broadcastParamsUpdate;
    expect(told).toEqual([['show_thinking_toggle', false, 'none'], ['reasoning_effort_change', true, 'low']]);
  });

  it('no bump→uncheck loop: turning ON bumps effort and the toggle STAYS on', () => {
    toggleShowThinking(true);
    expect(document.getElementById('reasoning-effort').value).toBe('low');
    expect(document.getElementById('show-thinking').checked).toBe(true);
  });
});

describe('showThinkingAtStart (how the toggle starts)', () => {
  const { showThinkingAtStart } = require(MODULE_PATH);

  test('shows the thinking when nothing is set', () => {
    expect(showThinkingAtStart(undefined, 'DeepSeek')).toBe(true);
    expect(showThinkingAtStart(null, 'Anthropic')).toBe(true);
  });

  test('starts hidden with Ollama when nothing is set', () => {
    expect(showThinkingAtStart(undefined, 'Ollama')).toBe(false);
  });

  test('keeps what the app or the user set', () => {
    expect(showThinkingAtStart(false, 'DeepSeek')).toBe(false);
    expect(showThinkingAtStart('false', 'DeepSeek')).toBe(false);
    expect(showThinkingAtStart(true, 'Ollama')).toBe(true);
    expect(showThinkingAtStart('true', 'Ollama')).toBe(true);
  });
});

describe('wantsThinking (for the app shown)', () => {
  const { wantsThinking } = require(MODULE_PATH);
  const apps = { ChatOllama: { group: 'Ollama' }, ChatOpenAI: { group: 'OpenAI' }, VoiceOpenAI: { group: 'OpenAI', show_thinking: false } };

  beforeEach(() => { window.getProviderFromGroup = (group) => group; });
  afterEach(() => { delete window.getProviderFromGroup; });

  it('is what was set, or else how the toggle starts with the provider of the app', () => {
    expect(wantsThinking({ app_name: 'ChatOllama' }, apps)).toBe(false);
    expect(wantsThinking({ app_name: 'ChatOpenAI' }, apps)).toBe(true);
    expect(wantsThinking({ app_name: 'VoiceOpenAI' }, apps)).toBe(false);
    expect(wantsThinking({ app_name: 'VoiceOpenAI', show_thinking: true }, apps)).toBe(true);
    expect(wantsThinking({ app_name: 'ChatOllama', show_thinking: true }, apps)).toBe(true);
    expect(wantsThinking({ app_name: 'ChatOpenAI', show_thinking: false }, apps)).toBe(false);
  });
});

describe('setShowThinking (the toggle for a model)', () => {
  let mod;
  const NONE_FIRST = { reasoning_effort: [['none', 'low'], 'none'] };
  const state = () => {
    const toggle = document.getElementById('show-thinking');
    const container = document.getElementById('thinking-display-container');
    return { shown: container.style.display !== 'none', on: toggle.checked, disabled: toggle.disabled, why: container.dataset.i18nTitle };
  };
  const at = (effort) => { document.getElementById('reasoning-effort').value = effort; };

  beforeEach(() => {
    jest.resetModules();
    document.body.className = '';
    document.body.innerHTML = '<div id="thinking-display-container"><input type="checkbox" id="show-thinking" checked></div>'
      + '<select id="reasoning-effort"><option>none</option><option>low</option></select>';
    mod = require(MODULE_PATH);
  });

  it.each([[{ supports_thinking: true }], [{ reasoning_effort: [['low'], 'low'] }]])('shows it as wanted for a model that thinks: %j', (spec) => {
    at('low');
    [false, true].forEach((wanted) => {
      mod.setShowThinking(spec, wanted);
      expect(state()).toEqual({ shown: true, on: wanted, disabled: false, why: undefined });
    });
  });

  it('hides it for a model that does not think', () => {
    mod.setShowThinking({}, true);
    expect(state().shown).toBe(false);
  });

  it('has it off at the effort "none" only for a model that does not think then', () => {
    at('none');
    mod.setShowThinking(NONE_FIRST, true);
    expect(state().on).toBe(false);
    mod.setShowThinking({ reasoning_effort: [['low'], 'low'] }, true);
    expect(state().on).toBe(true);
  });

  it('has it off, not to be turned on, and says why with a provider that returns no thinking; the next model has it as wanted', () => {
    at('low');
    mod.setShowThinking({ reasoning_effort: [['low'], 'low'], hides_thinking: true }, true);
    expect(state()).toEqual({ shown: true, on: false, disabled: true, why: 'ui.showThinkingUnavailable' });
    expect(document.getElementById('thinking-display-container').title).not.toBe('');
    mod.setShowThinking({ supports_thinking: true }, true);
    expect(state()).toEqual({ shown: true, on: true, disabled: false, why: undefined });
  });

  it('leaves the container alone in Live Conversation', () => {
    document.body.className = 'lc-app';
    document.getElementById('thinking-display-container').style.display = 'none';
    mod.setShowThinking({ supports_thinking: true }, true);
    expect(state().shown).toBe(false);
  });
});
