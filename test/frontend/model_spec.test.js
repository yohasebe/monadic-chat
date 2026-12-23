/**
 * @jest-environment jsdom
 */

const fs = require('fs');
const path = require('path');

describe('Model Specification', () => {
  // We'll extract the modelSpec object by requiring the file directly
  let modelSpec;
  
  beforeEach(() => {
    // Clear the require cache to ensure fresh loading
    const filePath = path.join(__dirname, '../../docker/services/ruby/public/js/monadic/model_spec.js');
    delete require.cache[require.resolve(filePath)];
    
    // Require the modelSpec directly - it exports via module.exports
    modelSpec = require(filePath);
  });
  
  it('should be defined as an object', () => {
    expect(modelSpec).toBeDefined();
    expect(typeof modelSpec).toBe('object');
  });
  
  it('should contain major AI models', () => {
    // Test for some key model categories
    expect(modelSpec['gpt-5.4']).toBeDefined();
    expect(modelSpec['claude-sonnet-4-6']).toBeDefined();
    expect(modelSpec['gemini-2.5-flash']).toBeDefined();
    expect(modelSpec['command-a-vision-07-2025']).toBeDefined();
    expect(modelSpec['command-a-reasoning-08-2025']).toBeDefined();
    expect(modelSpec['grok-4.3']).toBeDefined();
  });

  // Reasoning effort "none" on Claude: where the API thinks whenever
  // `thinking` is omitted, the Web UI and claude_helper send the lowest
  // listed effort instead. Checked here as well as in Ruby because both
  // stacks read this file.
  it('flags the Claude models that think when thinking is omitted', () => {
    const flagged = Object.keys(modelSpec).filter(m => m.startsWith('claude-') && modelSpec[m].thinking_on_by_default);
    expect(flagged.sort()).toEqual([
      'claude-fable-5', 'claude-fable-5-1', 'claude-fable-5-2', 'claude-haiku-5-5', 'claude-opus-5', 'claude-opus-5-5', 'claude-opus-5-6', 'claude-sonnet-5',
      'claude-sonnet-5-5', 'claude-sonnet-5-6'
    ]);
    flagged.forEach(m => {
      expect(modelSpec[m].supports_adaptive_thinking).toBe(true);
      // Listed lowest first, which is what the UI takes for "none"
      expect(modelSpec[m].reasoning_effort[0][0]).toBe('low');
      expect(modelSpec[m].reasoning_effort[0]).not.toContain('none');
    });
  });

  // The vocabularies the image tools' enums are built from. Kept here as well
  // as in Ruby because both stacks read the same file — a change that breaks
  // one should break the other.
  describe('Image generation options', () => {
    it('keeps the measured xAI vocabulary at provider level', () => {
      const xai = modelSpec.imageGenerationOptions.xai;
      expect(xai.models).toBeUndefined();
      expect(xai.quality).toEqual(['low', 'medium', 'high', 'auto']);
      expect(xai.aspect_ratio).toEqual([
        '1:1', '3:4', '4:3', '9:16', '16:9', '2:3', '3:2', '9:19.5',
        '19.5:9', '9:20', '20:9', '1:2', '2:1', '21:9', '5:2', 'auto'
      ]);
    });

    it('offers OpenAI only sizes the API still accepts', () => {
      const sizes = modelSpec.imageGenerationOptions.openai.size;
      // 256x256 and 512x512 are below gpt-image-2's minimum pixel budget and
      // answer 400; they were advertised long after DALL-E was removed.
      expect(sizes).not.toContain('256x256');
      expect(sizes).not.toContain('512x512');
      expect(sizes).toEqual(expect.arrayContaining(['1024x1024', '2048x2048']));
    });

    // Quality is the one image parameter whose accepted values differ per
    // model: gpt-image-2 answers "does not support quality 'xhigh'" while the
    // 2.5 models generate. A provider-wide list
    // cannot describe both, so the table is keyed by model — and there is no
    // provider-level `quality` left to fall back to.
    it('keys OpenAI quality by model rather than by provider', () => {
      const openai = modelSpec.imageGenerationOptions.openai;
      expect(openai.quality).toBeUndefined();
      expect(Object.keys(openai.models).sort())
        .toEqual(['gpt-image-2', 'gpt-image-2.5-flare', 'gpt-image-2.5-sunburst', 'gpt-image-2.6-flare', 'gpt-image-2.6-sunburst']);
    });

    it('gives each OpenAI image model the qualities it accepts', () => {
      const models = modelSpec.imageGenerationOptions.openai.models;
      // "standard" and "hd" are DALL-E 3 values.
      expect(models['gpt-image-2'].quality.slice().sort())
        .toEqual(['auto', 'high', 'low', 'medium']);
      ['gpt-image-2.5-flare', 'gpt-image-2.5-sunburst'].forEach((model) => {
        expect(models[model].quality.slice().sort())
          .toEqual(['auto', 'high', 'low', 'max', 'medium', 'xhigh']);
      });
    });

    it('describes every OpenAI image model it offers', () => {
      // A model in providerDefaults with no entry here resolves to no
      // vocabulary, which the generator treats as "cannot validate".
      const offered = modelSpec.providerDefaults.openai.image;
      const described = Object.keys(modelSpec.imageGenerationOptions.openai.models);
      offered.forEach((model) => expect(described).toContain(model));
    });

    it('offers no Gemini image model that the API has retired', () => {
      // Imagen 4.0 sunset on 2026-08-17 and is gone from the live model list,
      // so both the tool's enum and providerDefaults carry only the
      // conversational image models. They coincide today; they are separate
      // keys because the Imagen path uses a different endpoint shape and may
      // diverge again if a future Imagen ships.
      const conversational = modelSpec.imageGenerationOptions.gemini.model;
      expect(conversational).toEqual(['gemini-nano-banana-3', 'gemini-nano-banana-2.1', 'gemini-3-pro-image']);
      modelSpec.providerDefaults.gemini.image.forEach((id) => {
        expect(id).not.toMatch(/^imagen-/);
      });
    });
  });

  describe('DeepSeek Models', () => {
    it('catalogs the vision model as seeing and tool-capable', () => {
      const m = modelSpec['deepseek-v4-flash-vision-exp'];
      expect(m).toBeDefined();
      expect(m.vision_capability).toBe(true);
      expect(m.tool_capability).toBe(true);
      // It reasons by default; the thinking control is what makes it usable.
      expect(m.reasoning_content).toContain('disabled');
    });

    it('offers vision through the chat default, which sees images itself', () => {
      const d = modelSpec.providerDefaults.deepseek;
      expect(d.vision).toEqual(['deepseek-flash']);
      expect(d.chat[0]).toBe('deepseek-flash');
      expect(modelSpec['deepseek-flash'].vision_capability).toBe(true);
      expect(d.chat).not.toContain('deepseek-v4-flash-vision-exp');
    });
  });

  describe('September catalog refresh', () => {
    it.each(['grok-4.6', 'grok-4.7'])('pins the offered effort and limits for %s', (name) => {
      const m = modelSpec[name];
      expect(m.reasoning_effort).toEqual([['low', 'medium', 'high', 'xhigh'], 'low']);
      expect(m.context_window).toEqual([1, 500000]);
      expect(m.max_output_tokens).toEqual([1, 32768]);
      expect(m.vision_capability).toBe(true);
    });

    it.each(['gemini-3.6-flash', 'gemini-3.8-flash'])('pins thinking controls and limits for %s', (name) => {
      const m = modelSpec[name];
      expect(m.reasoning_effort).toEqual([['low', 'medium', 'high'], 'low']);
      expect(m.thinking_level).toEqual([['low', 'medium', 'high'], 'low']);
      expect(m.thinking_budget).toEqual({min: 128, max: 24576, can_disable: true,
        presets: {low: 8000, medium: 14000, high: 20000}});
      expect(m.context_window).toEqual([1048576]);
      expect(m.max_output_tokens).toEqual([1, 65536]);
    });

    it('promotes the new models and keeps the previous ones selectable', () => {
      const d = modelSpec.providerDefaults;
      expect(d.xai.vision.slice(0, 2)).toEqual(['grok-4.7', 'grok-4.6']);
      expect(d.xai.chat).toEqual(expect.arrayContaining(['grok-4.7', 'grok-4.6']));
      // xAI recommends Grok 4.7 for code; grok-build-0.1 has ended.
      expect(d.xai.code.slice(0, 2)).toEqual(['grok-4.7', 'grok-4.6']);
      expect(modelSpec['grok-build-0.1']).toMatchObject({deprecated: true, successor: 'grok-4.7'});
      ['vision', 'audio_transcription'].forEach((kind) => {
        expect(d.gemini[kind].slice(0, 2)).toEqual(['gemini-3.8-flash', 'gemini-3.6-flash']);
      });
      // Gemini 4 Neon is offered next to the default, which stays 3.8 Flash;
      // Gemini 4 Argon ends and goes to Gemini 4 Carbon.
      expect(d.gemini.chat.slice(0, 3)).toEqual(['gemini-3.8-flash', 'gemini-4-neon', 'gemini-3.6-flash']);
      expect(modelSpec['gemini-4-argon']).toMatchObject({deprecated: true, successor: 'gemini-4-carbon'});
      expect(modelSpec['gemini-3.7-flash']).toBeUndefined();
    });
  });

  describe('xAI Models', () => {
    it('catalogs grok-4.6 with vision and reasoning', () => {
      const m = modelSpec['grok-4.6'];
      expect(m).toBeDefined();
      // Text+image in, reasoning_effort accepted.
      expect(m.vision_capability).toBe(true);
      expect(m.tool_capability).toBe(true);
      expect(m.reasoning_effort).toBeDefined();
      expect(m.context_window[1]).toBe(500000);
    });

    it('defaults chat to grok-4.3 and vision to grok-4.7', () => {
      const d = modelSpec.providerDefaults.xai;
      expect(d.chat.slice(0, 2)).toEqual(['grok-4.3', 'grok-4.7']);
      expect(d.vision[0]).toBe('grok-4.7');
      // The previous flagships stay selectable rather than being dropped.
      expect(d.chat).toContain('grok-4.6');
      expect(d.chat).toContain('grok-4.5');
    });

    it('lists the selectable image models cheapest-first', () => {
      // Image models have no catalog entries, so this list is the only SSOT
      // for which ones exist; the generator validates against it.
      const image = modelSpec.providerDefaults.xai.image;
      expect(image[0]).toBe('grok-imagine-image');
      expect(image).toEqual(['grok-imagine-image', 'grok-imagine-image-2.0']);
      image.forEach((id) => expect(modelSpec[id]).toBeUndefined());
    });
  });

  describe('OpenAI Models', () => {
    it('should have correct parameters for GPT-5.4 model', () => {
      const model = modelSpec['gpt-5.4'];

      // Check essential parameters
      expect(model.context_window).toEqual([1, 1050000]);
      expect(model.max_output_tokens).toEqual([1, 128000]);
      expect(model.reasoning_effort[0]).toEqual(expect.arrayContaining(['none', 'low', 'medium', 'high', 'xhigh']));
      expect(model.vision_capability).toBe(true);
    });

    it('should have the correct capabilities for GPT models', () => {
      // Check vision capabilities for various models
      expect(modelSpec['gpt-5.4'].vision_capability).toBe(true);

      // Check tool capabilities
      expect(modelSpec['gpt-5.4'].tool_capability).toBe(true);
    });

    it('should have correct parameters for GPT-5.4-mini', () => {
      const model = modelSpec['gpt-5.4-mini'];
      expect(model).toBeDefined();
      expect(model.context_window).toEqual([1, 400000]);
      expect(model.max_output_tokens).toEqual([1, 128000]);
      expect(model.reasoning_effort[0]).toEqual(expect.arrayContaining(['low', 'medium', 'high']));
      expect(model.reasoning_effort[1]).toBe('low');
      expect(model.tool_capability).toBe(true);
      expect(model.vision_capability).toBe(true);
      expect(model.api_type).toBe('responses');
      expect(model.supports_web_search).toBe(true);
      expect(model.supports_pdf_upload).toBe(true);
      expect(model.supports_file_inputs).toBe(true);
      expect(model.skip_in_progress_events).toBe(true);
    });

    it('should have correct parameters for GPT-5.4-nano', () => {
      const model = modelSpec['gpt-5.4-nano'];
      expect(model).toBeDefined();
      expect(model.context_window).toEqual([1, 400000]);
      expect(model.max_output_tokens).toEqual([1, 128000]);
      expect(model.reasoning_effort[0]).toEqual(expect.arrayContaining(['low', 'medium', 'high']));
      expect(model.reasoning_effort[1]).toBe('low');
      expect(model.tool_capability).toBe(true);
      expect(model.vision_capability).toBe(true);
      expect(model.api_type).toBe('responses');
      expect(model.supports_web_search).toBe(true);
      expect(model.skip_in_progress_events).toBe(true);
      // Nano does not support PDF upload or file inputs
      expect(model.supports_pdf_upload).toBeUndefined();
      expect(model.supports_file_inputs).toBeUndefined();
    });
  });
  
  describe('Anthropic Models', () => {
    it('should have correct parameters for Claude Sonnet 4.6', () => {
      const model = modelSpec['claude-sonnet-4-6'];

      // Check essential parameters
      expect(model.context_window).toEqual([1, 1000000]);
      expect(model.max_output_tokens).toEqual([[1, 64000], 64000]);
      expect(model.thinking_budget).toEqual({
        min: 1024,
        default: 10000,
        max: null
      });
      expect(model.supports_thinking).toBe(true);
      expect(model.supports_adaptive_thinking).toBe(true);
      expect(model.tool_capability).toBe(true);
      expect(model.vision_capability).toBe(true);
    });

    it('should have 1M context for Claude Opus 5', () => {
      const model = modelSpec['claude-opus-5'];
      expect(model.context_window).toEqual([1, 1000000]);
      expect(model.max_output_tokens).toEqual([[1, 128000], 128000]);
      expect(model.beta_flags).toEqual([]);
    });

    it('should give Claude Opus 5 the adaptive-thinking contract (no extended thinking)', () => {
      const model = modelSpec['claude-opus-5'];
      expect(model.supports_adaptive_thinking).toBe(true);
      expect(model.rejects_sampling_params).toBe(true);
      expect(model.reasoning_effort[0]).toEqual(['low', 'medium', 'high', 'xhigh', 'max']);
      expect(model.supports_context_management).toBe(true);
    });

    it('should have 1M context for Claude Opus 4.8', () => {
      const model = modelSpec['claude-opus-4-8'];
      expect(model.context_window).toEqual([1, 1000000]);
      expect(model.beta_flags).toEqual([]);
    });

    it('should have 1M context for Claude Sonnet 4.6', () => {
      const model = modelSpec['claude-sonnet-4-6'];
      expect(model.context_window).toEqual([1, 1000000]);
      expect(model.beta_flags).toEqual([]);
    });

    it('should not have pdfs beta header on any Claude model', () => {
      const claudeModels = Object.keys(modelSpec).filter(k => k.startsWith('claude-'));
      claudeModels.forEach(modelName => {
        const model = modelSpec[modelName];
        if (model.beta_flags) {
          expect(model.beta_flags).not.toContain('pdfs-2024-09-25');
        }
      });
    });

    it('should not have structured_output_beta on GA models', () => {
      // These models have structured outputs GA (Jan 29, 2026)
      const gaModels = ['claude-opus-5', 'claude-opus-4-8', 'claude-opus-4-7', 'claude-sonnet-4-6', 'claude-sonnet-4-5-20250929', 'claude-haiku-4-5-20251001'];
      gaModels.forEach(modelName => {
        const model = modelSpec[modelName];
        if (model) {
          expect(model.structured_output_beta).toBeUndefined();
        }
      });
    });

    it('should have different vision capabilities for different Claude models', () => {
      // Claude Sonnet 4.6 should have vision support
      expect(modelSpec['claude-sonnet-4-6'].vision_capability).toBe(true);

      // Claude Haiku 4.5 has vision support
      expect(modelSpec['claude-haiku-4-5-20251001'].vision_capability).toBe(true);
    });

    it('should mark Opus 4.8 as supporting adaptive thinking', () => {
      expect(modelSpec['claude-opus-4-8'].supports_adaptive_thinking).toBe(true);
    });

    it('should mark Sonnet 4.6 as supporting adaptive thinking', () => {
      expect(modelSpec['claude-sonnet-4-6'].supports_adaptive_thinking).toBe(true);
    });

    it('should not mark older Claude models as supporting adaptive thinking', () => {
      expect(modelSpec['claude-haiku-4-5-20251001'].supports_adaptive_thinking).toBeUndefined();
    });
  });
  
  describe('Cohere Models', () => {
    it('should have correct parameters for Cohere models', () => {
      const model = modelSpec['command-a-vision-07-2025'];

      // Check essential parameters
      expect(model.context_window).toEqual([1, 128000]);
      expect(model.max_output_tokens).toEqual([1, 8000]);
      expect(model.temperature).toEqual([[0.0, 1.0], 0.3]);
      expect(model.top_p).toEqual([[0.01, 0.99], 0.75]);
    });

    it('should have different tool capabilities for different Cohere models', () => {
      expect(modelSpec['command-a-vision-07-2025'].tool_capability).toBe(false);
      expect(modelSpec['command-a-reasoning-08-2025'].tool_capability).toBe(true);
    });
  });
  
  describe('Parameter Validation', () => {
    it('should have valid temperature ranges for all models', () => {
      // Check a sample of models to ensure temperature ranges are valid
      Object.keys(modelSpec).forEach(modelName => {
        const model = modelSpec[modelName];
        if (model.temperature) {
          if (Array.isArray(model.temperature[0])) {
            // Format is [[min, max], default]
            expect(model.temperature[0][0]).toBeLessThanOrEqual(model.temperature[0][1]);
            expect(model.temperature[1]).toBeGreaterThanOrEqual(model.temperature[0][0]);
            expect(model.temperature[1]).toBeLessThanOrEqual(model.temperature[0][1]);
          }
        }
      });
    });
    
    it('should have valid context window values', () => {
      // Check a sample of models to ensure context window values are valid
      Object.keys(modelSpec).forEach(modelName => {
        const model = modelSpec[modelName];
        if (model.context_window) {
          // Check if context_window is an array with at least 2 elements
          if (Array.isArray(model.context_window) && model.context_window.length >= 2) {
            expect(model.context_window[0]).toBeLessThanOrEqual(model.context_window[1]);
            expect(model.context_window[0]).toBeGreaterThan(0);
          }
        }
      });
    });
  });
  
  describe('Model Properties', () => {
    it('should have consistent property structure', () => {
      // Define common properties that most models should have
      const commonProperties = [
        'context_window',
        'max_output_tokens'
      ];
      
      // Check that at least a majority of models have these properties
      let propertyCount = {};
      commonProperties.forEach(prop => propertyCount[prop] = 0);
      
      Object.keys(modelSpec).forEach(modelName => {
        const model = modelSpec[modelName];
        commonProperties.forEach(prop => {
          if (model[prop]) propertyCount[prop]++;
        });
      });
      
      // Most models should have these properties
      const modelCount = Object.keys(modelSpec).length;
      commonProperties.forEach(prop => {
        expect(propertyCount[prop]).toBeGreaterThan(modelCount * 0.5);
      });
    });
    
    it('should have boolean value for capability properties', () => {
      // Check capability properties are boolean
      const capabilityProps = ['vision_capability', 'tool_capability'];
      
      Object.keys(modelSpec).forEach(modelName => {
        const model = modelSpec[modelName];
        capabilityProps.forEach(prop => {
          if (model[prop] !== undefined) {
            expect(typeof model[prop]).toBe('boolean');
          }
        });
      });
    });
  });
});
