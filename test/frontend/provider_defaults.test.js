/**
 * @jest-environment jsdom
 */

const path = require('path');

describe('providerDefaults', () => {
  let modelSpec;
  let providerDefaults;

  beforeEach(() => {
    const filePath = path.join(__dirname, '../../docker/services/ruby/public/js/monadic/model_spec.js');
    delete require.cache[require.resolve(filePath)];

    modelSpec = require(filePath);
    providerDefaults = modelSpec.providerDefaults;
  });

  it('should be defined', () => {
    expect(providerDefaults).toBeDefined();
    expect(typeof providerDefaults).toBe('object');
  });

  it('should not appear in Object.keys(module.exports)', () => {
    // providerDefaults is non-enumerable to preserve backward compatibility
    expect(Object.keys(modelSpec)).not.toContain('providerDefaults');
  });

  it('should be accessible via property access', () => {
    expect(modelSpec.providerDefaults).toBeDefined();
    expect(modelSpec.providerDefaults).toBe(providerDefaults);
  });

  describe('provider coverage', () => {
    const expectedProviders = [
      'openai', 'anthropic', 'gemini', 'cohere',
      'mistral', 'xai', 'deepseek', 'ollama'
    ];

    expectedProviders.forEach(provider => {
      it(`should include ${provider}`, () => {
        expect(providerDefaults[provider]).toBeDefined();
        expect(providerDefaults[provider].chat).toBeDefined();
        expect(Array.isArray(providerDefaults[provider].chat)).toBe(true);
        expect(providerDefaults[provider].chat.length).toBeGreaterThan(0);
      });
    });
  });

  describe('category structure', () => {
    it('openai should have chat, code, vision, audio_transcription, image, and tts', () => {
      const openai = providerDefaults.openai;
      expect(openai.chat).toBeDefined();
      expect(openai.code).toBeDefined();
      expect(openai.vision).toBeDefined();
      expect(openai.audio_transcription).toBeDefined();
      expect(openai.image).toBeDefined();
      // openai.video removed (Sora API shutdown)
      expect(openai.tts).toBeDefined();
      // openai.embedding removed (local embeddings via multilingual-e5-base)
      expect(openai.embedding).toBeUndefined();
    });

    it('anthropic should have chat, code, and vision', () => {
      const anthropic = providerDefaults.anthropic;
      expect(anthropic.chat).toBeDefined();
      expect(anthropic.code).toBeDefined();
      expect(anthropic.vision).toBeDefined();
    });

    it('gemini should have chat, vision, audio_transcription, image, and video', () => {
      const gemini = providerDefaults.gemini;
      expect(gemini.chat).toBeDefined();
      expect(gemini.vision).toBeDefined();
      expect(gemini.audio_transcription).toBeDefined();
      expect(gemini.image).toBeDefined();
      expect(gemini.video).toBeDefined();
    });

    it('xai should have chat, code, vision, image, and video', () => {
      const xai = providerDefaults.xai;
      expect(xai.chat).toBeDefined();
      expect(xai.code).toBeDefined();
      expect(xai.vision).toBeDefined();
      expect(xai.image).toBeDefined();
      expect(xai.video).toBeDefined();
      expect(xai.video[0]).toBe('grok-imagine-video-1.5-lite');
    });
  });

  describe('default model values (first element)', () => {
    it('openai chat default is gpt-6.1-terra, with gpt-6.2-sol next and gpt-6.2-sol first for code', () => {
      expect(providerDefaults.openai.chat[0]).toBe('gpt-6.1-terra');
      expect(providerDefaults.openai.chat[1]).toBe('gpt-6.2-sol');
      expect(providerDefaults.openai.code[0]).toBe('gpt-6.2-sol');
    });

    it('anthropic chat default is claude-sonnet-5-6', () => {
      expect(providerDefaults.anthropic.chat[0]).toBe('claude-sonnet-5-6');
    });

    it('gemini chat default is gemini-4-hydrogen', () => {
      expect(providerDefaults.gemini.chat[0]).toBe('gemini-4-hydrogen');
    });

    it('xai code default is grok-4.7', () => {
      expect(providerDefaults.xai.code[0]).toBe('grok-4.7');
    });

    it('openai image default is gpt-image-2.5-flare', () => {
      expect(providerDefaults.openai.image[0]).toBe('gpt-image-2.5-flare');
    });

    it('openai video category removed (Sora API shutdown)', () => {
      expect(providerDefaults.openai.video).toBeUndefined();
    });

    it('openai tts default is gpt-audio-1.5', () => {
      expect(providerDefaults.openai.tts[0]).toBe('gpt-audio-1.5');
    });

    it('gemini image default is gemini-nano-banana-3', () => {
      expect(providerDefaults.gemini.image[0]).toBe('gemini-nano-banana-3');
    });

    it('gemini video default is gemini-omni-1.2-flash', () => {
      expect(providerDefaults.gemini.video[0]).toBe('gemini-omni-1.2-flash');
    });

    it('xai image default is grok-imagine-image', () => {
      expect(providerDefaults.xai.image[0]).toBe('grok-imagine-image');
    });

    it('openai embedding category removed (local Qdrant + multilingual-e5-base)', () => {
      expect(providerDefaults.openai.embedding).toBeUndefined();
    });
  });

  describe('all listed models exist in modelSpec', () => {
    // Some models are intentionally absent from modelSpec:
    // - Ollama models are dynamic/local and not registered in the static spec
    // - Audio transcription models use dedicated API endpoints, not the chat completions spec
    const skipProviders = new Set(['ollama']);
    const skipCategories = new Set(['audio_transcription', 'image', 'video', 'tts', 'music', 'embedding']);

    Object.entries(require(path.join(__dirname, '../../docker/services/ruby/public/js/monadic/model_spec.js')).providerDefaults || {}).forEach(([provider, categories]) => {
      if (skipProviders.has(provider)) return;
      Object.entries(categories).forEach(([category, models]) => {
        if (skipCategories.has(category)) return;
        models.forEach(model => {
          it(`${provider}/${category}: ${model} should exist in modelSpec`, () => {
            expect(modelSpec[model]).toBeDefined();
          });
        });
      });
    });
  });

  describe('window.providerDefaults in browser environment', () => {
    it('should set window.providerDefaults when window is defined', () => {
      // jsdom provides window, so the file should set it
      const filePath = path.join(__dirname, '../../docker/services/ruby/public/js/monadic/model_spec.js');
      delete require.cache[require.resolve(filePath)];

      // Execute in a fresh context that has window
      require(filePath);
      expect(window.providerDefaults).toBeDefined();
      expect(window.providerDefaults.openai).toBeDefined();
    });
  });
});
