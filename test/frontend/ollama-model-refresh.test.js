/**
 * @jest-environment jsdom
 */

// An Ollama app chosen after the page loaded shows the models installed now.
describe('refreshOllamaModels', () => {
  let installed;

  beforeEach(async () => {
    jest.resetModules();
    installed = { 'gpt-oss:20b': { tool_capability: true } };
    global.fetch = jest.fn((url) => Promise.resolve({
      ok: true,
      json: () => Promise.resolve(url === '/api/ollama/models' ? { models: installed } : {})
    }));
    window.modelSpec = {};
    window.apps = {
      ChatOllama: { group: 'Ollama', models: JSON.stringify(['gpt-oss:20b']) },
      CodingAssistantOllama: { group: 'Ollama', models: JSON.stringify(['gpt-oss:20b']) },
      ChatOpenAI: { group: 'OpenAI', models: JSON.stringify(['gpt-6.1-sol']) }
    };
    window.proceedWithAppChange = jest.fn();
    // The app the page shows as chosen.
    document.body.innerHTML = '<select id="apps"><option value="ChatOllama" selected>a</option><option value="ChatOpenAI">b</option></select>';
    require('../../docker/services/ruby/public/js/monadic/model_loader.js');
    // The page's own first load of the models is done before each case.
    await new Promise((resolve) => setTimeout(resolve, 0));
    global.fetch.mockClear();
  });

  it('leaves the app as it is when the installed models are the same', async () => {
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(false);
    expect(window.proceedWithAppChange).not.toHaveBeenCalled();
  });

  it('gives every Ollama app the models installed now and sets the chosen app up again', async () => {
    installed['qwen3:30b'] = { tool_capability: true };
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(true);
    expect(JSON.parse(window.apps.ChatOllama.models)).toEqual(['gpt-oss:20b', 'qwen3:30b']);
    expect(JSON.parse(window.apps.CodingAssistantOllama.models)).toEqual(['gpt-oss:20b', 'qwen3:30b']);
    expect(JSON.parse(window.apps.ChatOpenAI.models)).toEqual(['gpt-6.1-sol']);
    expect(window.modelSpec['qwen3:30b']).toEqual({ tool_capability: true });
    expect(window.proceedWithAppChange).toHaveBeenCalledWith('ChatOllama', { settings: null });
  });

  it('takes what the models can do when the list is the same and the page held the names alone', async () => {
    window.modelSpec['gpt-oss:20b'] = undefined;
    installed['gpt-oss:20b'] = { tool_capability: true, supports_thinking: true };
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(true);
    expect(window.modelSpec['gpt-oss:20b']).toEqual({ tool_capability: true, supports_thinking: true });
    expect(window.proceedWithAppChange).toHaveBeenCalledWith('ChatOllama', { settings: null });

    window.proceedWithAppChange.mockClear();
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(false);
    expect(window.proceedWithAppChange).not.toHaveBeenCalled();
  });

  it('keeps what is chosen in the app, and tells the server what it came to', async () => {
    global.params = { app_name: 'ChatOllama', model: 'gpt-oss:20b', temperature: 0.2 };
    window.broadcastParamsUpdate = jest.fn();
    installed['qwen3:30b'] = { tool_capability: true };
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(true);
    expect(window.proceedWithAppChange).toHaveBeenCalledWith('ChatOllama', { settings: { app_name: 'ChatOllama', model: 'gpt-oss:20b', temperature: 0.2 } });
    expect(window.broadcastParamsUpdate).toHaveBeenCalledTimes(1);
    delete global.params;
    delete window.broadcastParamsUpdate;
  });

  it('does not set the page back to an app left while Ollama was asked', async () => {
    document.getElementById('apps').value = 'ChatOpenAI';
    installed['qwen3:30b'] = { tool_capability: true };
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(false);
    expect(window.proceedWithAppChange).not.toHaveBeenCalled();
    expect(JSON.parse(window.apps.ChatOllama.models)).toEqual(['gpt-oss:20b', 'qwen3:30b']);
  });

  it('sets up the Ollama app chosen meanwhile, with the models installed now', async () => {
    document.getElementById('apps').insertAdjacentHTML('beforeend', '<option value="CodingAssistantOllama">c</option>');
    document.getElementById('apps').value = 'CodingAssistantOllama';
    installed['qwen3:30b'] = { tool_capability: true };
    expect(await window.refreshOllamaModels('ChatOllama')).toBe(true);
    expect(window.proceedWithAppChange).toHaveBeenCalledTimes(1);
    expect(window.proceedWithAppChange).toHaveBeenCalledWith('CodingAssistantOllama', { settings: null });
  });

  it('does nothing for an app of another provider', async () => {
    expect(await window.refreshOllamaModels('ChatOpenAI')).toBe(false);
    expect(global.fetch).not.toHaveBeenCalledWith('/api/ollama/models');
  });
});
