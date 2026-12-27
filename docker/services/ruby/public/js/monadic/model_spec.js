const modelSpec = {
  // gpt-5 models
  "gpt-5": {
    "deprecated": true,
    "sunset_date": "2026-12-11",
    "successor": "gpt-6.2-sol",
    "context_window" : [1, 400000],
    "max_output_tokens" : [1, 128000],
    "reasoning_effort": [["minimal", "low", "medium", "high"], "minimal"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true,
    "feature_constraints": {
      "reasoning_effort": {
        "incompatible_with": {
          "web_search": ["minimal"]
        }
      }
    }
  },
  "gpt-5-mini": {
    "deprecated": true,
    "sunset_date": "2026-12-11",
    "successor": "gpt-6.1-terra",
    "context_window" : [1, 400000],
    "max_output_tokens" : [1, 128000],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-5-nano": {
    "deprecated": true,
    "sunset_date": "2026-12-11",
    "successor": "gpt-6-luna",
    "context_window" : [1, 400000],
    "max_output_tokens" : [1, 128000],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "api_type": "responses",
    "supports_web_search": true,
    "skip_in_progress_events": true
  },
  // gpt-5.1 models
  "gpt-5.1": {
    "deprecated": true,
    "sunset_date": "2027-04-01",
    "successor": "gpt-6-sol",
    "context_window" : [1, 400000],
    "max_output_tokens" : [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-5.3-codex": {
    "deprecated": true,
    "sunset_date": "2027-04-01",
    "successor": "gpt-6-sol",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "api_type": "responses",
    "supports_streaming": true,
    "supports_temperature": false,
    "supports_top_p": false,
    "supports_presence_penalty": false,
    "supports_frequency_penalty": false,
    "supports_structured_output": true,
    "is_agent_model": true,
    "agent_type": "coding",
    "adaptive_reasoning": true,
    "supports_web_search": true,
    "supports_pdf": false,
    "skip_in_progress_events": true
  },
  "gpt-5.2-codex": {
    "deprecated": true,
    "sunset_date": "2026-07-23",
    "successor": "gpt-5.6-sol",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "api_type": "responses",
    "supports_streaming": true,
    "supports_temperature": false,
    "supports_top_p": false,
    "supports_presence_penalty": false,
    "supports_frequency_penalty": false,
    "supports_structured_output": true,
    "is_agent_model": true,
    "agent_type": "coding",
    "adaptive_reasoning": true,
    "supports_web_search": true,
    "supports_pdf": false,
    "skip_in_progress_events": true
  },
  "gpt-5.1-codex": {
    "deprecated": true,
    "sunset_date": "2026-07-23",
    "successor": "gpt-5.6-sol",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "api_type": "responses",
    "supports_streaming": true,
    "supports_temperature": false,
    "supports_top_p": false,
    "supports_presence_penalty": false,
    "supports_frequency_penalty": false,
    "supports_structured_output": true,
    "is_agent_model": true,
    "agent_type": "coding",
    "adaptive_reasoning": true,
    "supports_web_search": false,
    "supports_pdf": false,
    "skip_in_progress_events": true
  },
  "gpt-5.1-codex-mini": {
    "deprecated": true,
    "sunset_date": "2026-07-23",
    "successor": "gpt-5.6-terra",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "api_type": "responses",
    "supports_streaming": true,
    "supports_temperature": false,
    "supports_top_p": false,
    "supports_presence_penalty": false,
    "supports_frequency_penalty": false,
    "supports_structured_output": true,
    "is_agent_model": true,
    "agent_type": "coding",
    "adaptive_reasoning": true,
    "supports_web_search": false,
    "supports_pdf": false,
    "skip_in_progress_events": true
  },
  "gpt-5.1-codex-max": {
    "deprecated": true,
    "sunset_date": "2026-07-23",
    "successor": "gpt-5.6-sol",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "medium", "high", "xhigh"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "api_type": "responses",
    "supports_streaming": true,
    "supports_temperature": false,
    "supports_top_p": false,
    "supports_presence_penalty": false,
    "supports_frequency_penalty": false,
    "supports_structured_output": true,
    "is_agent_model": true,
    "agent_type": "coding",
    "adaptive_reasoning": true,
    "supports_web_search": false,
    "supports_pdf": false,
    "skip_in_progress_events": true
  },
  // gpt-5.2 models (GPT-5.2 Thinking)
  "gpt-5.2": {
    "context_window" : [1, 400000],
    "max_output_tokens" : [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // -------------------------------------------------------------------------
  // GPT-5.6 family (Sol / Terra / Luna, released 2026-07-09). All three:
  // 1.05M context, 128K output, text+image in / text out, Responses API,
  // knowledge cutoff 2026-02-16. Positioning per OpenAI: Sol = flagship for
  // complex reasoning/agentic coding ($5/$30 per 1M), Terra = default tier
  // balancing intelligence and cost ($2.50/$15), Luna = cost-optimized
  // ($1/$6). Reasoning effort: the API's error enum lists none…xhigh, and
  // "max" (the announced Max mode) is additionally accepted and echoed by all
  // three models; "ultra" is
  // rejected (ChatGPT-side only), so it is intentionally absent here.
  // -------------------------------------------------------------------------
  // GPT-6 Astra — OpenAI's frontier model. Four restrictions:
  //   * reasoning effort accepts low..max only; "none" and "minimal" 400
  //   * temperature and top_p are rejected outright
  //   * function tools require the Responses API — Chat Completions returns
  //     "Function tools with reasoning_effort are not supported"; api_type
  //     below already routes there
  //   * logprobs unsupported
  // Priced above the 5.6 family ($10/$50 per MTok, doubled past 272K input),
  // so it stays out of providerDefaults — opt-in via the model dropdown.
  "gpt-6-astra": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "medium"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // GPT-6.2 Astra and Sol (2026-11-17): reasoning cannot be turned off
  // ("none" is a 400; the API lists low..max), so the app default is the
  // lowest level. Function tools go through the Responses API. Astra is
  // priced at four times Sol and stays out of providerDefaults' code list.
  "gpt-6.2-astra": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-6.2-sol": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // GPT-6.1 Sol (2026-09-29): same price and limits as GPT-6 Sol, but
  // reasoning cannot be turned off — "none" is a 400 (the API lists low..max,
  // default medium). The app default is the lowest level; an app
  // asking for "none" gets it too (openai_helper#openai_effort_for).
  "gpt-6.1-sol": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // PDF and document input (input_file) answered correctly in the app.
  "gpt-6.1-terra": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh", "max"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-6-sol": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh", "max"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-5.6-sol": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh", "max"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-5.6-terra": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh", "max"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-6-luna": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh", "max"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  "gpt-5.6-luna": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh", "max"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // GPT-5.5 (new generation, 1M context, shares gpt-5.4 architecture)
  "gpt-5.5": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // GPT-5.4 Thinking (frontier model, 1M context, computer use)
  "gpt-5.4": {
    "context_window": [1, 1050000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh"], "none"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "supports_structured_output": true,
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // GPT-5.4 Mini (cost-efficient, 400K context, tool search, computer use, compaction)
  "gpt-5.4-mini": {
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "api_type": "responses",
    "supports_web_search": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "skip_in_progress_events": true
  },
  // GPT-5.4 Nano (high-volume simple tasks, 400K context, compaction)
  "gpt-5.4-nano": {
    "deprecated": true,
    "sunset_date": "2027-04-01",
    "successor": "gpt-6-luna",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "reasoning_effort": [["none", "low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "verbosity": [["low", "medium", "high"], "medium"],
    "api_type": "responses",
    "supports_web_search": true,
    "skip_in_progress_events": true
  },
  // Gemini 3 Pro Image (Nano Banana Pro) — image generation only, GA 2026-05-28
  "gemini-3-pro-image": {
    "context_window": [1, 32000],
    "max_output_tokens": [1, 8192],
    "vision_capability": true,
    "image_generation": true,
    "supports_web_search": false,
    "skip_in_progress_events": true
  },
  // gpt-4o models
  "gpt-4o": {
    "context_window" : [1, 128000],
    "max_output_tokens" : [1, 16384],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "deprecated": true,
    "sunset_date": "2027-01-14",
    "successor": "gpt-6-luna"
  },
  "gpt-4o-mini": {
    "context_window" : [1, 128000],
    "max_output_tokens" : [1, 16384],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_pdf_upload": true,
    "supports_file_inputs": true,
    "deprecated": true,
    "sunset_date": "2027-01-14",
    "successor": "gpt-6-luna"
  },
  // GPT-5-Codex (agent model for coding tasks)
  "gpt-5-codex": {
    "deprecated": true,
    "sunset_date": "2026-07-23",
    "successor": "gpt-5.6-sol",
    "context_window": [1, 400000],
    "max_output_tokens": [1, 128000],
    "tool_capability": true,
    "vision_capability": false,
    "api_type": "responses",
    "supports_streaming": true,
    "supports_temperature": false,
    "supports_top_p": false,
    "supports_presence_penalty": false,
    "supports_frequency_penalty": false,
    "is_agent_model": true,
    "agent_type": "coding",
    "adaptive_reasoning": true,
    "supports_web_search": false,
    "supports_pdf": false,
    "supports_pdf_upload": false
  },
  // Claude Fable 5.2: thinking always on; with the advisor tool it accepts
  // only Fable 5.2 or Mythos 5.2 as the advisor.
  "claude-fable-5-2": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "rejects_forced_tool_choice": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": [],
    "advisor_models": ["claude-mythos-5-2", "claude-fable-5-2"]
  },
  // Anthropic models
  // Fable is Anthropic's top tier (above Opus). Same API contract as Opus
  // 4.7/4.8 — adaptive thinking only, rejects sampling params, effort
  // [low..max]. Premium-priced ($10/$50 per MTok, 2x Opus) so both Fable
  // models stay out of providerDefaults — opt-in via the model dropdown only.
  //
  // Fable 5.1 succeeds Fable 5 at the same price. Two flags drive its
  // differences (Fable 5 has neither):
  //   rejects_forced_tool_choice  tool_choice "any"/"tool" return 400
  //   thinking_block_binding      a thinking block is bound to the prefix
  //                               that produced it, so replaying one after
  //                               system/tools/messages changed is a 400
  // Fable 5 stays selectable; Anthropic has announced no sunset.
  "claude-fable-5-1": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "rejects_forced_tool_choice": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": [],
    "advisor_models": ["claude-mythos-5-2", "claude-fable-5-2", "claude-mythos-5-1", "claude-fable-5-1"],
    "unavailable_fallback": "claude-opus-5-5"
  },
  "claude-fable-5": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": [],
    "unavailable_fallback": "claude-opus-5"
  },
  // Opus 5.6: the request contract of Opus 5.5 (thinking always on, medium
  // effort when none is sent). It needs 30-day data retention: an
  // organization without it gets a 400, and goes on with the fallback.
  "claude-opus-5-6": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "medium"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "rejects_forced_tool_choice": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": [],
    "advisor_models": ["claude-mythos-5-2", "claude-fable-5-2", "claude-mythos-5-1", "claude-fable-5-1", "claude-mythos-5", "claude-fable-5", "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5"],
    "unavailable_fallback": "claude-opus-5-5"
  },
  // Opus 5.5 uses adaptive thinking and prefix-bound thinking blocks.
  "claude-opus-5-5": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "rejects_forced_tool_choice": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  // Claude Opus 5 — for complex agentic coding and enterprise work.
  // Capabilities verified identical to claude-sonnet-5 via the Models API
  // (effort low..max, adaptive thinking only, context management incl. compact,
  // structured outputs, PDF/image input). Same price tier as Opus 4.8.
  "claude-opus-5": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  "claude-opus-4-8": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  "claude-opus-4-7": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  // Sonnet 5.6: the request contract of Sonnet 5.5, with medium effort when
  // none is sent and fewer models as its advisor.
  "claude-sonnet-5-6": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "medium"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "rejects_forced_tool_choice": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": [],
    "advisor_models": ["claude-mythos-5-2", "claude-fable-5-2", "claude-mythos-5-1", "claude-fable-5-1", "claude-mythos-5", "claude-fable-5", "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-6"]
  },
  // Claude Sonnet 5.5 — the current Sonnet, same price and limits as Sonnet 5.
  // `thinking: {type: "disabled"}`, non-default temperature and
  // forced tool_choice all return 400; thinking blocks are bound to the
  // conversation (drop_block accepted with adaptive thinking). Omitting
  // `thinking` runs adaptive at the default effort (high), as on Sonnet 5.
  "claude-sonnet-5-5": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "rejects_forced_tool_choice": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  "claude-sonnet-5": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "high"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  "claude-sonnet-4-6": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 64000], 64000],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  // Claude Haiku 5.5 (2026-10-07): thinks when `thinking`
  // is omitted and returns its thinking only with display "summarized";
  // temperature other than the default and `between_tools` are 400;
  // thinking.type "disabled" and forced tool_choice are accepted; thinking
  // blocks are bound to their prefix (drop_block reports the dropped block).
  "claude-haiku-5-5": {
    "context_window" : [1, 1000000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 128000], 128000],
    "reasoning_effort": [["low", "medium", "high", "xhigh", "max"], "medium"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_adaptive_thinking": true,
    "thinking_on_by_default": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "rejects_sampling_params": true,
    "thinking_block_binding": true,
    "thinking_display_default_omitted": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": []
  },
  "claude-haiku-4-5-20251001": {
    "context_window" : [1, 200000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 64000], 64000],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": false,
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "beta_flags": []
  },
  "claude-sonnet-4-5-20250929": {
    "deprecated": true,
    "sunset_date": "2026-11-30",
    "successor": "claude-sonnet-5-6",
    "context_window" : [1, 200000],
    "api_version": "2023-06-01",
    "max_output_tokens" : [[1, 64000], 64000],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "thinking_budget": {
      "min": 1024,
      "default": 10000,
      "max": null
    },
    "supports_web_search": true,
    "supports_pdf": true,
    "supports_streaming": true,
    "supports_context_management": true,
    "context_awareness": true,
    "structured_output": true,
    "structured_output_mode": "json_schema",
    "beta_flags": [
      "interleaved-thinking-2025-05-14"
    ]
  },
  // Cohere models
  "command-a-03-2025": {
    "context_window" : [1, 256000],
    "max_output_tokens" : [1, 8000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.01, 0.99], 0.75],
    "frequency_penalty": [[0.0, 1.0], 0.0],
    "presence_penalty": [[0.0, 1.0], 0.0],
    "tool_capability": true,
    "vision_capability": false
  },
  "command-a-vision-07-2025": {
    "context_window" : [1, 128000],
    "max_output_tokens" : [1, 8000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.01, 0.99], 0.75],
    "frequency_penalty": [[0.0, 1.0], 0.0],
    "presence_penalty": [[0.0, 1.0], 0.0],
    "tool_capability": false,
    "vision_capability": true,
  },
  "command-a-reasoning-08-2025": {
    "context_window" : [1, 256000],
    "max_output_tokens" : [1, 32000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.01, 0.99], 0.75],
    "frequency_penalty": [[0.0, 1.0], 0.0],
    "supports_thinking": true,
    "presence_penalty": [[0.0, 1.0], 0.0],
    "tool_capability": true,
    "reasoning_effort": [["disabled", "enabled"], "enabled"],
    "reasoning_model": true
  },
  // Command A+ (Cohere flagship, MoE 25B active / 218B total).
  // Unifies vision + reasoning + tool use; 128k context but 64k output.
  // Older command-a-* entries remain for long-context (256k) workloads.
  "command-a-plus-05-2026": {
    "context_window" : [1, 128000],
    "max_output_tokens" : [1, 64000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.01, 0.99], 0.75],
    "frequency_penalty": [[0.0, 1.0], 0.0],
    "presence_penalty": [[0.0, 1.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true,
    "supports_structured_output": true,
    "reasoning_effort": [["disabled", "enabled"], "enabled"],
    "native_multiturn_reasoning": true
  },
  // North Mini Code (Cohere's first agentic-coding model; MoE 30B total / 3B
  // active, Apache 2.0). Reasoning-native and verified to handle the native
  // Cohere v2 multi-turn tool flow without the single-text flattening that
  // command-a-reasoning needs (`native_multiturn_reasoning`). Context shown per
  // Cohere's published 256k spec.
  "north-mini-code-1-0": {
    "context_window" : [1, 256000],
    "max_output_tokens" : [1, 64000],
    "tool_capability": true,
    "supports_thinking": true,
    "reasoning_model": true,
    "reasoning_effort": [["disabled", "enabled"], "enabled"],
    "supports_structured_output": true,
    "native_multiturn_reasoning": true
  },
  // Gemini models
  // Budget bounds and presets are application choices, not
  // the API's accepted range. The selected default effort remains low.
  "gemini-3.6-flash": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "medium", "high"], "low"],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "presets": {
        "low": 8000,
        "medium": 14000,
        "high": 20000
      }
    },
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "stt_capability": true,
    "stt_provider": "gemini"
  },
  // Same measured limits and thinking controls; minimal is rejected.
  "gemini-3.8-flash": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "medium", "high"], "low"],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "presets": {
        "low": 8000,
        "medium": 14000,
        "high": 20000
      }
    },
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "stt_capability": true,
    "stt_provider": "gemini"
  },
  // Stable alias of the gemini-3-flash-preview line. Superseded by
  // gemini-3.6-flash (default since beta.29); kept for pinned sessions.
  "gemini-3.5-flash": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "deprecated": true,
    "successor": "gemini-3.6-flash"
  },
  "gemini-3-flash-preview": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "deprecated": true,
    "sunset_date": "2026-06-25",
    "successor": "gemini-3.6-flash"
  },
  // Gemini 4 Argon (2026-10-13): thinking levels low,
  // medium and high (minimal is 400); thinkingBudget 0 and temperature are
  // accepted; function calls, images and Google Search work.
  "gemini-4-argon": {
    "deprecated": true,
    "sunset_date": "2026-12-15",
    "successor": "gemini-4-carbon",
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "medium", "high"], "medium"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "medium", "high"], "medium"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true
  },
  // Gemini 4 Neon (2026-11-18): thinking levels low to xhigh; output up to
  // 64K.
  "gemini-4-neon": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "medium", "high", "xhigh"], "low"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true
  },
  // Gemini 4 Hydrogen (2026-11-12): thinking levels low to xhigh (minimal is
  // 400); input, thinking and output share the context window.
  "gemini-4-hydrogen": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "medium", "high", "xhigh"], "low"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true
  },
  // Gemini 4 Carbon (2026-11-10): thinking levels low, medium and high.
  "gemini-4-carbon": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "medium", "high"], "medium"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "medium", "high"], "medium"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true
  },
  "gemini-3.1-pro-preview": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["low", "high"], "low"],
    "supports_thinking": true,
    "supports_thinking_level": true,
    "thinking_level": [["low", "high"], "low"],
    "thinking_budget": {
      "min": 1024,
      "max": 32768,
      "can_disable": false,
      "presets": {
        "low": 8000,
        "high": 20000
      }
    },
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true
  },
  "gemini-3.1-pro-preview-customtools": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "ui_hidden": true
  },
  // gemini-3.5-flash-lite — fastest, lowest-cost 3.5 model. Thinking is off by
  // default; positive thinkingBudget presets are accepted, thinkingBudget:0 is
  // rejected (guarded because "none" is nulled before budget computation).
  "gemini-3.5-flash-lite": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true
  },
  // Superseded by gemini-3.5-flash-lite; kept for pinned sessions.
  "gemini-3.1-flash-lite": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 24576,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "deprecated": true,
    "successor": "gemini-3.5-flash-lite"
  },
  // Nano Banana 3 (2026-12-08, paid tier only): the same generateContent
  // reply as 2.1, from a prompt and from an inline video.
  "gemini-nano-banana-3": {
    "context_window": [131072],
    "max_output_tokens": [1, 65536],
    "vision_capability": true,
    "image_generation": true,
    "supports_video_to_image": true,
    "supports_web_search": true,
    "skip_in_progress_events": true
  },
  // Nano Banana 2.1 (2026-10-06), the successor of 3.1 Flash Image: the
  // same generateContent reply (inline JPEG), from a prompt and
  // from an inline video.
  "gemini-nano-banana-2.1": {
    "context_window": [131072],
    "max_output_tokens": [1, 32768],
    "vision_capability": true,
    "image_generation": true,
    "supports_video_to_image": true,
    "supports_web_search": true,
    "skip_in_progress_events": true
  },
  // Gemini 3.1 Flash Image (Nano Banana 2) — image generation + video-to-image, GA 2026-05-28
  "gemini-3.1-flash-image": {
    "deprecated": true,
    "successor": "gemini-nano-banana-2.1",
    "context_window": [131072],
    "max_output_tokens": [1, 32768],
    "vision_capability": true,
    "image_generation": true,
    "supports_video_to_image": true,
    "supports_web_search": true,
    "skip_in_progress_events": true
  },
  "gemini-2.5-flash-lite": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 512,
      "max": 24576,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "deprecated": true,
    "sunset_date": "2026-07-22",
    "successor": "gemini-3.5-flash-lite"
  },
  "gemini-2.5-flash": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 20000,
      "can_disable": true,
      "default_disabled": true,
      "presets": {
        "none": 0,
        "low": 512,
        "medium": 8000,
        "high": 20000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "deprecated": true,
    "sunset_date": "2026-06-17",
    "successor": "gemini-3.6-flash",
    "stt_provider": "gemini"
  },
  "gemini-2.5-pro": {
    "context_window" : [1048576],
    "max_output_tokens" : [1, 65536],
    "thinking_budget": {
      "min": 128,
      "max": 32768,
      "can_disable": false,
      "presets": {
        "none": 128,
        "low": 5000,
        "medium": 20000,
        "high": 28000
      }
    },
    "top_p": [[0.0, 1.0], 0.95],
    "tool_capability": true,
    "vision_capability": true,
    "supports_web_search": true,
    "supports_pdf": true,
    "deprecated": true,
    "sunset_date": "2026-06-17",
    "successor": "gemini-3.1-pro-preview"
  },
  // Mistral models
  // devstral models (agentic code). Devstral 2 was retired 2026-07-31; the
  // alias now answers as mistral-medium-3-5, so the
  // catalog points saved selections there.
  "devstral-latest": {
    "deprecated": true,
    "successor": "mistral-medium-3-5",
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true
  },
  // codestral models (code completion)
  "codestral-latest": {
    "deprecated": true,
    "sunset_date": "2026-12-31",
    "successor": "mistral-large-4",
    "max_output_tokens" : [1, 256000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true
  },
  "mistral-large-latest": {
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true
  },
  // Mistral 5 (2026-12-17, public preview): 1M context, takes images, and
  // reasons at low, high or max (high when the field is missing).
  "mistral-5-flash": {
    "context_window": [1, 1048576],
    "max_output_tokens" : [1, 256000],
    "temperature": [[0.0, 1.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["low", "high", "max"], "low"]
  },
  "mistral-5-nano": {
    "context_window": [1, 1048576],
    "max_output_tokens" : [1, 256000],
    "temperature": [[0.0, 1.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["low", "high", "max"], "low"]
  },
  // Mistral Large 4 (public preview 2026-10-06): open-weight multimodal MoE
  // (1.05T total, 49B active). The API reports a 524,288-token context
  // (the model page says 1M). reasoning_effort accepts low/medium/high and
  // rejects "none"; it reasons at every level and returns the reasoning as
  // structured thinking parts, so "low" is the least reasoning there is.
  "mistral-large-4": {
    "context_window": [1, 524288],
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["low", "medium", "high"], "low"]
  },
  // Z.ai GLM 5.3, hosted by Mistral (third-party open-weight, text only,
  // 1M context, 128k output). reasoning_effort accepts low/high/max and
  // rejects "none"; WITHOUT the parameter it reasons at about max, so the
  // helper sends the lowest level when no reasoning is asked for
  // (mistral_effort_for). "low" is close to no reasoning.
  "zai-glm-5-3": {
    "context_window": [1, 1048576],
    "max_output_tokens" : [1, 128000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": false,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["low", "high", "max"], "low"]
  },
  // GLM 5.4: as GLM 5.3, and it takes images.
  "zai-glm-5-4": {
    "context_window": [1, 1048576],
    "max_output_tokens" : [1, 128000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["low", "high", "max"], "low"]
  },
  // GLM 5.3 Flash (2026-10-22): same reasoning values as GLM 5.3 (none and
  // medium return 400), and it takes images.
  "zai-glm-5-3-flash": {
    "context_window": [1, 1048576],
    "max_output_tokens" : [1, 128000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["low", "high", "max"], "low"]
  },
  // Mistral Medium 3.5: frontier-class multimodal, agentic + coding,
  // 256k context, function calling, structured outputs. The Mistral API
  // accepts only "none" or "high" for reasoning_effort on this family —
  // "low"/"medium" return 400 — so pin the enum here so the UI never
  // offers an unsupported value.
  "mistral-medium-3-5": {
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["none", "high"], "none"],
    "deprecated": true,
    "sunset_date": "2027-04-30",
    "successor": "mistral-large-4"
  },
  // Mistral Small 4 (mistral-small-2603): hybrid instruct+reasoning+coding,
  // 256k context, 119B params with 6.5B active, cost-efficient.
  // Same reasoning_effort enum constraint as Medium 3.5.
  "mistral-small-2603": {
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_structured_output": true,
    "supports_thinking": true,
    "reasoning_effort": [["none", "high"], "none"]
  },
  "mistral-ocr-latest": {
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "vision_capability": true
  },
  // magistral models (reasoning models)
  "magistral-small-latest": {
    "deprecated": true,
    "sunset_date": "2026-07-31",
    "successor": "mistral-small-2603",
    "context_window" : [1, 40000],
    "max_output_tokens" : [1, 40000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true
  },
  "magistral-medium-latest": {
    "deprecated": true,
    "sunset_date": "2026-07-31",
    "successor": "mistral-medium-3-5",
    "context_window" : [1, 128000],
    "max_output_tokens" : [1, 128000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true
  },
  "mistral-small-latest": {
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "supports_thinking": true
  },
  // Mistral Labs experimental models (retired 2026-04-30; gone from the model
  // list, kept so saved sessions reach the successor Mistral names)
  "labs-mistral-small-creative": {
    "deprecated": true,
    "successor": "ministral-8b-latest",
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 0.8],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": false
  },
  // ministral models
  "ministral-3b-latest": {
    "max_output_tokens" : [1, 131000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true
  },
  "ministral-8b-latest": {
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true
  },
  "ministral-14b-latest": {
    "max_output_tokens" : [1, 262000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true
  },
  // open models (retired 2026-07-31; kept so saved sessions reach the
  // successor Mistral names)
  "open-mistral-nemo": {
    "deprecated": true,
    "successor": "ministral-8b-latest",
    "max_output_tokens" : [1, 131000],
    "temperature": [[0.0, 1.0], 0.3],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true
  },
  // xAI models
  "grok-4.20-0309-reasoning": {
    "context_window" : [1, 2000000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true
  },
  "grok-4.20-0309-non-reasoning": {
    "context_window" : [1, 2000000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true
  },
  "grok-4.20-multi-agent-0309": {
    "context_window" : [1, 2000000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true
  },
  // Unified flagship. Sampling parameters are partially restricted:
  // temperature and top_p are accepted, but presence_penalty /
  // frequency_penalty are rejected, so they are intentionally absent.
  // Context window is 1M, smaller than the 4.20 family's 2M.
  // reasoning_effort: low / medium / high (xAI 2026-05 announcement).
  "grok-4.3": {
    "context_window" : [1, 1000000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  // grok-4.5 (Grok 4.5) — xAI's V9-architecture frontier model (2026-07).
  // 500K context, text+image in / text out. Reasoning model (emits
  // reasoning_content) with selectable reasoning_effort (low/medium/high),
  // tool calling, web search, and structured output. Pricing ~$2 in / $6 out /
  // ~$0.50 cached per 1M (long-context tier ~doubles above the 200K threshold).
  // presence_penalty / frequency_penalty omitted to match the grok-4.3
  // sampling-restriction posture.
  // grok-4.6 — same base pricing as grok-4.5, but
  // cached input costs more ($0.50/$1.00 vs $0.30/$0.60), so a cache-heavy
  // workload is not automatically cheaper on the newer model. It has no
  // alias: "grok-4.6-latest" fails rather than resolving.
  "grok-4.6": {
    "context_window" : [1, 500000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "reasoning_effort": [["low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  // Capabilities other than context, vision and effort follow the 4.6
  // contract, including its application output cap of 32768.
  "grok-4.7": {
    "context_window" : [1, 500000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "reasoning_effort": [["low", "medium", "high", "xhigh"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  "grok-4.5": {
    "context_window" : [1, 500000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  // grok-build-0.1 (Grok Build 0.1) — xAI's fast agentic-coding model
  // (public beta). Rebrand/successor of grok-code-fast-1 (xAI lists
  // grok-code-fast-1 as an alias). 256k context, text+image in / text out,
  // tool calling + structured output + reasoning. Same pricing as grok-4.3
  // ($1/$2/$0.20 cached). presence_penalty / frequency_penalty are omitted
  // to match the grok-4.3 sampling-restriction posture.
  "grok-build-0.1": {
    "deprecated": true,
    "sunset_date": "2026-11-19",
    "successor": "grok-4.7",
    "context_window" : [1, 256000],
    "max_output_tokens" : [1, 32768],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "reasoning_effort": [["low", "medium", "high"], "low"],
    "tool_capability": true,
    "vision_capability": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  // Meta Muse models, over the Responses API (effort "none" is refused; the
  // reasoning itself is not returned, only its summary). The output limits
  // are the app's own: Meta's pages give one for Ember alone.
  "muse-spark-1.3": {
    "context_window" : [1, 1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["minimal", "low", "medium", "high", "xhigh", "max"], "low"],
    "hides_thinking": true,
    "tool_capability": true,
    "vision_capability": true,
    "supports_pdf": true,
    "supports_pdf_upload": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  "muse-ember-1.1": {
    "context_window" : [1, 1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["minimal", "low", "medium", "high", "xhigh", "max"], "low"],
    "hides_thinking": true,
    "tool_capability": true,
    "vision_capability": true,
    "supports_pdf": true,
    "supports_pdf_upload": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  "muse-wonder-1.0": {
    "context_window" : [1, 1048576],
    "max_output_tokens" : [1, 65536],
    "reasoning_effort": [["minimal", "low", "medium", "high", "xhigh", "max"], "low"],
    "hides_thinking": true,
    "tool_capability": true,
    "vision_capability": true,
    "supports_pdf": true,
    "supports_pdf_upload": true,
    "websearch_capability": true,
    "supports_web_search": true,
    "supports_parallel_function_calling": true,
    "structured_output": true
  },
  // DeepSeek models
  // V4.1 Flash (2026-09-10, updated 2026-10-17): sees images natively. The
  // V4 Flash names below are retired and answer as this model.
  "deepseek-flash": {
    "context_window" : [1, 1000000],
    "max_output_tokens" : [1, 384000],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "reasoning_content": ["disabled", "enabled"],
    "reasoning_effort": [["none", "low", "high", "max"], "high"]
  },
  // V4 series: unified models with thinking/non-thinking mode toggle
  "deepseek-v4-flash": {
    "deprecated": true,
    "successor": "deepseek-flash",
    "context_window" : [1, 1000000],
    "max_output_tokens" : [1, 384000],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "reasoning_content": ["disabled", "enabled"],
    "reasoning_effort": [["none", "low", "high", "max"], "high"]
  },
  "deepseek-v4-pro": {
    "context_window" : [1, 1000000],
    "max_output_tokens" : [1, 384000],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "reasoning_content": ["disabled", "enabled"],
    "reasoning_effort": [["none", "low", "high", "max"], "high"]
  },
  // Retired; the vendor routes this name to deepseek-flash, which reads images.
  "deepseek-v4-flash-vision-exp": {
    "deprecated": true,
    "successor": "deepseek-flash",
    "context_window" : [1, 1000000],
    "max_output_tokens" : [1, 384000],
    "temperature": [[0.0, 2.0], 1.0],
    "top_p": [[0.0, 1.0], 1.0],
    "presence_penalty": [[-2.0, 2.0], 0.0],
    "frequency_penalty": [[-2.0, 2.0], 0.0],
    "tool_capability": true,
    "vision_capability": true,
    "reasoning_content": ["disabled", "enabled"],
    "reasoning_effort": [["none", "low", "high", "max"], "high"]
  },
  // Ollama models (local inference)
  // NOTE: Ollama model capabilities are normally fetched dynamically via
  // /api/ollama/models (see model_loader.js). This static entry exists only
  // as a safety net — it ensures the default model's tools and thinking panel
  // still work if Ollama was unreachable at page load.
  // Dynamic entries override this when Ollama is available.
  "gpt-oss:20b": {
    "context_window": [1, 131072],
    "max_output_tokens": [1, 32768],
    "tool_capability": true,
    "vision_capability": false,
    "supports_thinking": true
  },

  // -------------------------------------------------------------------------
  // TTS model metadata (Expressive Speech SSOT)
  //
  // `tts_family` matches the canonical family keys used by
  // TtsTextProcessors.family_for (Ruby) and TtsTagSanitizer.familyFor (JS).
  // `tts_voices` is the list the UI uses when it gates the voice dropdown by
  // the active TTS model.
  // -------------------------------------------------------------------------
  // OpenAI speech: the audio model of Chat Completions, asked to read a text
  // as written (Monadic::Utils::OpenAIAudioSpeech). The style of speaking
  // goes in its system message (instruction family). It has no speed: the
  // speed is applied in playback, or to a file with ffmpeg.
  "gpt-audio-1.5": {
    "tts_capability": true,
    "tts_family": "openai-instruction",
    "tts_voices": ["alloy", "ash", "ballad", "coral", "echo", "fable",
                   "onyx", "nova", "sage", "shimmer", "verse", "marin", "cedar"],
    "tts_default_voice": "coral",
    "tts_audio_formats": ["mp3", "opus", "aac", "flac", "wav", "pcm16"],
    "tts_streaming": false,
    "tts_speed": "playback"
  },
  "grok-tts": {
    "tts_capability": true,
    "tts_family": "xai",
    // Authoritative built-in voice roster from xAI GET /v1/tts/voices
    // (all natively multilingual). `eve` is the xAI default. Keep in sync
    // with the grok-tts-voice options in views/index.erb.
    "tts_voices": ["altair", "ara", "atlas", "carina", "castor", "celeste",
      "cosmo", "eve", "helios", "helix", "iris", "kepler", "leo", "lumen",
      "luna", "lux", "naksh", "orion", "perseus", "rex", "rigel", "sal",
      "sirius", "ursa", "zagan", "zenith"]
  },
  "gemini-3.8-flash-tts": {
    "tts_capability": true,
    "tts_family": "gemini",
    "tts_style_directive": "bracket_cue"
  },
  "gemini-3.8-flash-lite-tts": {
    "tts_capability": true,
    "tts_family": "gemini",
    // Reads a style cue aloud as part of the script, even in brackets and
    // not on every call, so none is sent. Inline tags in the text still work.
    "tts_style_directive": "omit"
  },
  // Stops 2026-12-18.
  "gemini-3.1-flash-tts-preview": {
    "deprecated": true,
    "sunset_date": "2026-12-18",
    "successor": "gemini-3.8-flash-tts",
    "tts_capability": true,
    "tts_family": "gemini"
  },
  // Stops 2026-12-18.
  "gemini-2.5-flash-preview-tts": {
    "deprecated": true,
    "sunset_date": "2026-12-18",
    "successor": "gemini-3.8-flash-tts",
    "tts_capability": true,
    "tts_family": "gemini",
    "tts_pace_prefix": true
  },
  // Stops 2026-12-18.
  "gemini-2.5-pro-preview-tts": {
    "deprecated": true,
    "sunset_date": "2026-12-18",
    "successor": "gemini-3.8-flash-tts",
    "tts_capability": true,
    "tts_family": "gemini",
    "tts_pace_prefix": true
  },
  // Mistral still serves 26.03; Monadic moved to Voxtral 3, so a saved
  // choice follows the successor.
  "voxtral-mini-tts-2603": {
    "tts_capability": true,
    "tts_family": "mistral",
    "deprecated": true,
    "successor": "voxtral-mini-tts-3-0"
  },
  // Voxtral 3 (2026-10-20): the same /v1/audio/speech request as 26.03.
  "voxtral-mini-tts-3-0": {
    "tts_capability": true,
    "tts_family": "mistral"
  },
  // Voxtral 3.1 (2026-12-21, public preview): the same request as 3.0.
  "voxtral-mini-tts-3-1": {
    "tts_capability": true,
    "tts_family": "mistral"
  },
  // Eleven v4 and v4 Turbo (2026-09-28): play the same inline audio tags as
  // v3 ("[laughs]" is performed, not read); /stream refuses
  // optimize_streaming_latency (400).
  "eleven_v4": {
    "tts_capability": true,
    "tts_family": "elevenlabs-v3",
    "tts_latency_option": false
  },
  "eleven_v4_turbo": {
    "tts_capability": true,
    "tts_family": "elevenlabs-v3",
    "tts_latency_option": false
  },
  // Sent to the convert endpoint (the whole file), the app's choice for v3;
  // refuses previous_text (400).
  "eleven_v3": {
    "tts_capability": true,
    "tts_family": "elevenlabs-v3",
    "tts_endpoint": "convert",
    "tts_previous_text": false
  },
  "eleven_multilingual_v2": {
    "tts_capability": true,
    "tts_family": "elevenlabs"
  },
  "eleven_flash_v2_5": {
    "tts_capability": true,
    "tts_family": "elevenlabs"
  },

  // -------------------------------------------------------------------------
  // STT model metadata (Speech-to-Text capability SSOT)
  //
  // Entries exist for models that need metadata beyond "appears in
  // providerDefaults.audio_transcription":
  //
  //   stt_provider               which API transcribes this model. The Ruby
  //                              dispatcher (`stt_api_request`), the frontend
  //                              gate (`stt-gate.js`) and the transcription
  //                              agent all read it instead of matching on the
  //                              model name. Omitted means OpenAI.
  //   supports_realtime_streaming  eligible for the realtime STT path.
  //
  // Model names are not a reliable substitute: `gemini-3.5-transcribe` shares
  // the `gemini-` prefix with the models handled by `gemini_stt_api_request`
  // but needs the Interactions API, and prefix matching sends it to a path
  // that returns an empty transcript with no error.
  // -------------------------------------------------------------------------
  "gpt-realtime-whisper": {
    "stt_capability": true,
    "supports_realtime_streaming": true
  },
  // OpenAI retires whisper-1, gpt-4o-transcribe, gpt-4o-mini-transcribe and
  // gpt-4o-transcribe-diarize on 2027-02-26 (announced 2026-08-26).
  // gpt-transcribe replaces the first three on /v1/audio/transcriptions — it
  // accepts response_format "json" with
  // logprobs and a language hint, which is everything this codebase asks of
  // them. It does NOT accept "diarized_json", and gpt-live-transcribe has no
  // batch endpoint at all, so speaker diarization has no successor yet: the
  // diarize entry below carries the sunset date without one, and stays
  // selectable until a replacement exists.
  // supports_segment_transcription: transcribes audio
  // appended and committed by the client in a realtime transcription session
  // with turn detection off — one item per commit, usage in seconds. The
  // timed transcript of video and audio relies on exactly that.
  "gpt-transcribe": {
    "stt_capability": true,
    "supports_segment_transcription": true
  },
  // Streaming counterpart of gpt-transcribe. Accepted by realtime sessions
  // only ("Invalid URL" on /v1/audio/transcriptions), so it is not offered in
  // the batch selector.
  "gpt-live-transcribe": {
    "stt_capability": true,
    "supports_realtime_streaming": true
  },
  "gpt-4o-mini-transcribe-2025-12-15": {
    "stt_capability": true,
    "deprecated": true,
    "sunset_date": "2027-02-26",
    "successor": "gpt-transcribe"
  },
  "gpt-4o-transcribe": {
    "stt_capability": true,
    "deprecated": true,
    "sunset_date": "2027-02-26",
    "successor": "gpt-transcribe"
  },
  "whisper-1": {
    "stt_capability": true,
    "deprecated": true,
    "sunset_date": "2027-02-26",
    "successor": "gpt-transcribe"
  },
  // No successor: gpt-transcribe rejects diarized_json and gpt-live-transcribe
  // has no batch endpoint. Left un-deprecated so it stays selectable — hiding
  // it would remove speaker diarization with nothing to migrate to.
  "gpt-4o-transcribe-diarize": {
    "stt_capability": true,
    "sunset_date": "2027-02-26"
  },
  "scribe_v3": {
    "stt_capability": true,
    "stt_provider": "elevenlabs"
  },
  "scribe_v2": {
    "stt_capability": true,
    "stt_provider": "elevenlabs"
  },
  "scribe_v1_experimental": {
    "deprecated": true,
    "successor": "scribe_v2",
    "stt_capability": true,
    "stt_provider": "elevenlabs"
  },
  // Takes no "auto" as the language; a saved model follows the successor.
  "cohere-transcribe-03-2026": {
    "stt_capability": true,
    "stt_provider": "cohere",
    "deprecated": true,
    "successor": "cohere-transcribe-2.0"
  },
  "cohere-transcribe-2.0": {
    "stt_capability": true,
    "stt_provider": "cohere"
  },
  // Voxtral Mini Transcribe 2 (26.02). The 25.07 name was retired
  // 2026-05-31 and now answers as voxtral-mini-latest.
  // Mistral still serves 26.02; Monadic moved to Transcribe 3, so a saved
  // model follows the successor.
  "voxtral-mini-2602": {
    "stt_capability": true,
    "stt_provider": "mistral",
    "deprecated": true,
    "successor": "voxtral-mini-transcribe-3-0"
  },
  // Voxtral Mini Transcribe 3 (2026-10-20): the same request as 26.02.
  "voxtral-mini-transcribe-3-0": {
    "stt_capability": true,
    "stt_provider": "mistral"
  },
  // Voxtral Transcribe 3.1 (2026-12-21, public preview): the same request.
  "voxtral-mini-transcribe-3-1": {
    "stt_capability": true,
    "stt_provider": "mistral"
  },
  "voxtral-small-transcribe-3-1": {
    "stt_capability": true,
    "stt_provider": "mistral"
  },
  "voxtral-mini-transcribe-2507": {
    "deprecated": true,
    "successor": "voxtral-mini-2602",
    "stt_capability": true,
    "stt_provider": "mistral"
  },
  "xai-stt": {
    "stt_capability": true,
    "stt_provider": "xai"
  },
  "muse-voice-transcribe-1.0": {
    "stt_capability": true,
    "stt_provider": "meta"
  },

  // -------------------------------------------------------------------------
  // STS model metadata (Speech-to-Speech realtime capability SSOT)
  //
  // Entries only exist for models that run a full speech-to-speech session
  // over a provider realtime API (OpenAI Realtime / xAI Realtime) — gated
  // by `supports_speech_to_speech`.
  // The Ruby accessor (`ModelSpec.supports_speech_to_speech?`) reads this
  // flag to gate the STS path.
  //
  // Selector behaviour differs from the speech flags above. An STS model IS
  // the conversation model for an STS session, so it stays selectable in the
  // curated list (an app declaring one in MDSL is opting into STS on purpose)
  // and is dropped only from show-all — i.e. model_utils.js
  // filterModelsForAllMode excludes it, utilities.js listModels does not.
  // Excluding it in listModels made the STS path unreachable, since the
  // curated list never passes through filterModelsForAllMode.
  // -------------------------------------------------------------------------
  // sts_provider selects the server-side bridge profile (connection facts,
  // payload dialect, accounting) — data-driven so the bridge never guesses
  // from model-name prefixes.
  "gpt-realtime-2.1": {
    "supports_speech_to_speech": true,
    "sts_provider": "openai",
    "sts_voice": "alloy",
    "sts_voices": ["alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse", "marin", "cedar"],
    "sts_speed_capability": true,
    "sts_semantic_vad_capability": true,
    "sts_tools_capability": true,
    "sts_audio_rates": { "input": 32.0, "output": 64.0 }
  },
  // The smaller realtime model: same endpoint, session shape, voices and
  // function calls. sts_audio_rates is USD per 1M audio tokens, used for
  // the cost estimate of a turn.
  "gpt-realtime-2.1-mini": {
    "supports_speech_to_speech": true,
    "sts_provider": "openai",
    "sts_voice": "alloy",
    "sts_voices": ["alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse", "marin", "cedar"],
    "sts_speed_capability": true,
    "sts_semantic_vad_capability": true,
    "sts_tools_capability": true,
    "sts_audio_rates": { "input": 10.0, "output": 20.0 }
  },
  // A session with no turns (v1/live/sessions), both sides speaking when
  // they will: one voice. Its tools are those of the model behind it, given
  // as the session starts.
  "gpt-live-1.2": {
    "supports_speech_to_speech": true,
    "sts_provider": "openai_live",
    "sts_tools_capability": true,
    "sts_voice": "marin",
    "sts_voices": ["marin"]
  },

  // Meta's realtime voice model. Its tools are those of the chat model that
  // does the work of a conversation. Each voice is made for one language;
  // jade (English) is the provider's default.
  "muse-realtime-voice-1.0": {
    "supports_speech_to_speech": true,
    "sts_provider": "meta_live",
    "sts_tools_capability": true,
    "sts_voice": "jade",
    "sts_voices": ["jade", "rain", "sun", "album", "almanac", "amber", "anchor", "apricot", "dawn", "gold",
                   "andes", "cinder", "hawk", "lamp", "magnolia", "orchard", "pier", "podium", "robin", "spring", "swan",
                   "summit", "bison", "cedar", "bedrock", "boulder", "gravel", "alloy", "atlas", "bolt"]
  },

  // xAI realtime speech-to-speech (wss://api.x.ai/v1/realtime). Note: the
  // server silently substitutes another model for names it does not know
  // (grok-voice-3.0 as of 2026-10-17) and reports the one it chose in
  // session.created, so the STS bridge validates that echo and stops on
  // mismatch. Same session shape, events and function calls as 2.0; the
  // user transcript arrives as .completed only.
  // Voices: the IDs of the TTS REST API (the realtime endpoint itself
  // accepts any string silently, so names come from the shared TTS voice
  // registry).
  "grok-voice-3.0": {
    "supports_speech_to_speech": true,
    "sts_provider": "xai",
    "sts_tools_capability": true,
    "sts_voice": "eve",
    "sts_voices": ["ara", "rex", "sal", "eve", "leo",
                   "carina", "zagan", "helix", "orion", "luna", "iris", "altair",
                   "zenith", "perseus", "helios", "lux", "kepler", "rigel", "cosmo",
                   "celeste", "ursa", "sirius", "lumen", "castor", "naksh", "atlas"]
  },

  // Renamed by xAI to grok-voice-2.0 (the server now reports that name, so
  // the exact-match check above stopped every session) and deprecated in
  // favour of grok-voice-3.0. Kept so saved sessions resolve to the successor.
  "grok-voice-think-fast-2.0": {
    "deprecated": true,
    "successor": "grok-voice-3.0",
    "supports_speech_to_speech": true,
    "sts_provider": "xai",
    "sts_tools_capability": true,
    "sts_voice": "eve",
    "sts_voices": ["ara", "rex", "sal", "eve", "leo",
                   "carina", "zagan", "helix", "orion", "luna", "iris", "altair",
                   "zenith", "perseus", "helios", "lux", "kepler", "rigel", "cosmo",
                   "celeste", "ursa", "sirius", "lumen", "castor", "naksh", "atlas"]
  },

  // Gemini Live (BidiGenerateContent). Input 16kHz / output 24kHz;
  // transcription is incremental both ways; 15-minute session cap
  // (reconnect re-seeds from the canon).
  // Voices: all 30 prebuilt names are accepted in the Live setup.
  // Gemini 3.8 Live (2026-09-15), the successor of 3.1 Flash Live Preview.
  // Spoken input is transcribed; the reply is audio with its transcript, and
  // function calls work.
  "gemini-3.8-live": {
    "supports_speech_to_speech": true,
    "sts_provider": "gemini",
    "sts_tools_capability": true,
    "sts_voice": "Kore",
    "sts_voices": ["Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus",
                   "Aoede", "Callirrhoe", "Autonoe", "Enceladus", "Iapetus",
                   "Umbriel", "Algieba", "Despina", "Erinome", "Algenib",
                   "Rasalgethi", "Laomedeia", "Achernar", "Alnilam", "Schedar",
                   "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi",
                   "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat"]
  },
  // Gemini 4 Live: same Live setup, audio formats and function calls as
  // 3.8 Live.
  "gemini-4-live": {
    "supports_speech_to_speech": true,
    "sts_provider": "gemini",
    "sts_tools_capability": true,
    "sts_voice": "Kore",
    "sts_voices": ["Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus",
                   "Aoede", "Callirrhoe", "Autonoe", "Enceladus", "Iapetus",
                   "Umbriel", "Algieba", "Despina", "Erinome", "Algenib",
                   "Rasalgethi", "Laomedeia", "Achernar", "Alnilam", "Schedar",
                   "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi",
                   "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat"]
  },
  "gemini-3.1-flash-live-preview": {
    "deprecated": true,
    "sunset_date": "2026-11-17",
    "successor": "gemini-3.8-live",
    "supports_speech_to_speech": true,
    "sts_provider": "gemini",
    "sts_tools_capability": true,
    "sts_voice": "Kore",
    "sts_voices": ["Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus",
                   "Aoede", "Callirrhoe", "Autonoe", "Enceladus", "Iapetus",
                   "Umbriel", "Algieba", "Despina", "Erinome", "Algenib",
                   "Rasalgethi", "Laomedeia", "Achernar", "Alnilam", "Schedar",
                   "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi",
                   "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat"]
  },

  // -------------------------------------------------------------------------
  // Music model metadata (Music generation capability SSOT)
  //
  // These models are resolved inside the generation tool from
  // providerDefaults.gemini.music (see gemini_helper.rb
  // generate_music_with_lyria), never via a chat dropdown. The
  // `music_capability` flag keeps them out of chat model selectors
  // (utilities.js listModels, model_utils.js filterModelsForAllMode).
  // -------------------------------------------------------------------------
  "lyria-3.5": {
    "music_capability": true
  },
  "lyria-3-clip-preview": {
    "music_capability": true
  },
  // ElevenLabs Music, offered by Music Generator only when ELEVENLABS_API_KEY
  // is set (apps/music_generator/music_generator_tools.rb).
  "music_v2_5": {
    "music_capability": true
  }
}

/**
 * Provider Defaults (SSOT)
 *
 * Purpose: Defines which models to use by default for each provider × category.
 * This is separate from modelSpec above, which defines model *capabilities*.
 *
 * Structure: { provider: { category: [model1, model2, ...] } }
 *   - First element = primary default (used when no model is explicitly specified)
 *   - List order = priority (fallback order)
 *   - Categories: chat, code, vision, web_search, audio_transcription, image, video, tts, embedding
 *
 * How it's used:
 *   - MDSL apps without explicit `model` → providerDefaults[provider].chat[0]
 *   - Ruby agents → ModelSpec.default_chat_model("openai"), .default_code_model, etc.
 *   - Frontend UI → pre-selects the default model in dropdowns
 *
 * When adding a new model: add its definition to modelSpec above, then update
 * providerDefaults here if it should become a default.
 */
const providerDefaults = {
  "openai": {
    // Fast and less costly first; Coding Assistant, Code Interpreter and
    // Jupyter Notebook name gpt-6.2-sol in their MDSL.
    "chat": ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-terra", "gpt-5.6-sol", "gpt-5.6-luna", "gpt-5.4", "gpt-5.4-mini", "gpt-5.5", "gpt-5.2"],
    "code": ["gpt-6.2-sol", "gpt-6-sol", "gpt-5.6-sol", "gpt-5.4-mini"],
    "vision": ["gpt-6-luna", "gpt-5.6-luna", "gpt-5.4-mini"],
    "audio_transcription": ["gpt-transcribe"],
    // First entry is the default. gpt-image-2 stops 2027-02-10.
    "image": ["gpt-image-2.5-flare", "gpt-image-2.5-sunburst", "gpt-image-2.6-flare", "gpt-image-2.6-sunburst", "gpt-image-2"],
    "tts": ["gpt-audio-1.5"]
  },
  "anthropic": {
    "chat": ["claude-sonnet-5-6", "claude-haiku-5-5", "claude-haiku-4-5-20251001"],
    "code": ["claude-sonnet-5-6"],
    "vision": ["claude-haiku-5-5"]
  },
  "gemini": {
    "chat": ["gemini-4-hydrogen", "gemini-3.8-flash", "gemini-4-neon", "gemini-3.6-flash", "gemini-3.1-pro-preview"],
    "vision": ["gemini-3.8-flash", "gemini-3.6-flash"],
    "audio_transcription": ["gemini-3.8-flash", "gemini-3.6-flash"],
    // Imagen 4.0 is retired, so only the conversational image models
    // remain.
    "image": ["gemini-nano-banana-3", "gemini-nano-banana-2.1", "gemini-3-pro-image"],
    // Gemini Omni over the Interactions API (scripts/generators/video_generator_gemini.rb);
    // Veo 3.1, its predecessor, is listed by Google to stop 2026-10-22.
    "video": ["gemini-omni-1.2-flash"],
    "music": ["lyria-3.5", "lyria-3-clip-preview"],
    // The preview TTS models (deprecated, stop 2026-12-18) are not offered.
    "tts": ["gemini-3.8-flash-tts", "gemini-3.8-flash-lite-tts"]
  },
  "cohere": {
    "chat": ["command-a-plus-05-2026", "command-a-03-2025", "command-a-reasoning-08-2025"],
    "vision": ["command-a-plus-05-2026"],
    "audio_transcription": ["cohere-transcribe-2.0"]
  },
  "mistral": {
    "chat": ["mistral-5-flash", "mistral-5-nano", "mistral-large-4", "zai-glm-5-4", "zai-glm-5-3", "zai-glm-5-3-flash"],
    "code": ["mistral-5-flash", "mistral-large-4", "mistral-small-2603"],
    "vision": ["mistral-5-flash", "mistral-small-2603"],
    // The model that runs a chat's web searches (shared_tools/mistral_search.rb).
    // The 5 models refuse Mistral's web search.
    "web_search": ["mistral-large-4"],
    "tts": ["voxtral-mini-tts-3-0", "voxtral-mini-tts-3-1"],
    "audio_transcription": ["voxtral-mini-transcribe-3-0", "voxtral-mini-transcribe-3-1", "voxtral-small-transcribe-3-1"]
  },
  "xai": {
    // Fast and less costly first; Coding Assistant, Code Interpreter, Jupyter
    // Notebook and AutoForge name grok-4.7 in their MDSL.
    "chat": ["grok-4.3", "grok-4.7", "grok-4.6", "grok-4.5", "grok-4.20-0309-non-reasoning", "grok-4.20-0309-reasoning", "grok-4.20-multi-agent-0309"],
    "code": ["grok-4.7", "grok-4.6", "grok-4.5", "grok-4.3"],
    "vision": ["grok-4.7", "grok-4.6", "grok-4.5", "grok-4.3"],
    // Image models, cheapest first; the
    // first is the default. These have no catalog entries, so this list is
    // the only SSOT for which image models exist.
    "image": ["grok-imagine-image", "grok-imagine-image-2.0"],
    // text-to-video default. Image-to-video is routed to grok-imagine-video-1.5
    // in scripts/generators/video_generator_grok.rb.
    "video": ["grok-imagine-video-1.5-lite", "grok-imagine-video"],
    "tts": ["grok-tts"],
    "audio_transcription": ["xai-stt"]
  },
  "deepseek": {
    "chat": ["deepseek-flash", "deepseek-v4-pro"],
    // deepseek-flash sees images itself; the helper swaps to this only from a
    // model that cannot (deepseek-v4-pro).
    "vision": ["deepseek-flash"]
  },
  "meta": {
    "chat": ["muse-spark-1.3", "muse-ember-1.1", "muse-wonder-1.0"],
    "vision": ["muse-spark-1.3"],
    "image": ["muse-image-2.0"],
    "video": ["muse-video-2.0"],
    "audio_transcription": ["muse-voice-transcribe-1.0"]
  },
  "ollama": {
    "chat": ["gpt-oss:20b"]
  },
  "elevenlabs": {
    "tts": ["eleven_v3", "eleven_multilingual_v2", "eleven_flash_v2_5", "eleven_v4", "eleven_v4_turbo"],
    "audio_transcription": ["scribe_v2"],
    "music": ["music_v2_5"]
  }
};

// -------------------------------------------------------------------------
// Unsupported providers: offered nowhere. Their apps are not loaded, their
// speech choices and API key fields are not shown, and nothing sends them a
// request. Their entries above, their helpers and their MDSL files stay; to
// offer a provider again, remove it here. Keys are providerDefaults keys.
// Read by Monadic::Utils::ModelSpec (Ruby), the browser and the Electron
// main process (key check and the Settings window).
// -------------------------------------------------------------------------
const unsupportedProviders = {};

// -------------------------------------------------------------------------
// Withheld tools: tools a provider's models are not offered, in any app.
// Keys are providerDefaults keys, then tool names. `except` lists the models
// of that provider that are offered the tool all the same; to offer it to
// every model again, remove the entry.
// Read by Monadic::Utils::ModelSpec (Ruby).
// -------------------------------------------------------------------------
const withheldTools = {
  "cohere": {
    "draw_on_whiteboard": { "except": [] }
  }
};

// What each provider's image generation accepts, per parameter.
//
// The MDSL tool definitions read these instead of repeating them: an enum
// copied into a tool definition drifts silently when the provider's models
// change, and the model then picks a value that the API rejects. That is not
// hypothetical — the OpenAI tool advertised the DALL·E-era sizes 256x256 and
// 512x512 and the qualities "standard" and "hd" long after DALL·E was removed
// (2026-05-12), and the API rejects every one of them with 400.
//
// `seed` is documented in
// OpenAI's image guide but rejected as an unknown parameter, so it is absent.
const imageGenerationOptions = {
  "openai": {
    // Constraints behind the list: max edge 3840, multiples of 16, ratio <= 3:1,
    // 655,360-8,294,400 total pixels — which is why the small legacy sizes fail.
    // Larger sizes cost proportionally more output tokens.
    "size": ["auto", "1024x1024", "1536x1024", "1024x1536", "1792x1024", "1024x1792",
             "2048x2048", "2048x1152", "3840x2160", "2160x3840"],
    // Quality is per model: gpt-image-2 rejects `xhigh` ("The model
    // 'gpt-image-2' does not support quality 'xhigh'"), while the 2.5 models
    // accept it and `max`.
    // A model listed in providerDefaults.openai.image must appear here, and a
    // model absent from this table is not resolvable — callers stop rather
    // than guess. Parameters other than the ones named here fall through to
    // the provider-level values above.
    "models": {
      "gpt-image-2": {
        "quality": ["auto", "low", "medium", "high"]
      },
      "gpt-image-2.5-flare": {
        "quality": ["auto", "low", "medium", "high", "xhigh", "max"]
      },
      "gpt-image-2.5-sunburst": {
        "quality": ["auto", "low", "medium", "high", "xhigh", "max"]
      },
      "gpt-image-2.6-flare": {
        "quality": ["auto", "low", "medium", "high", "xhigh", "max"]
      },
      "gpt-image-2.6-sunburst": {
        "quality": ["auto", "low", "medium", "high", "xhigh", "max"]
      }
    },
    "output_format": ["png", "jpeg", "webp"],
    // transparent requires png or webp; entered preview 2026-08-20.
    "background": ["auto", "transparent", "opaque"],
    "input_fidelity": ["low", "high"]
  },
  "xai": {
    // These request values are
    // shared by the xAI image models, so no per-model table is needed.
    "quality": ["low", "medium", "high", "auto"],
    "aspect_ratio": ["1:1", "3:4", "4:3", "9:16", "16:9", "2:3", "3:2",
                     "9:19.5", "19.5:9", "9:20", "20:9", "1:2", "2:1", "21:9", "5:2", "auto"]
  },
  "meta": {
    // Any width x height within 262,144-4,608,000 pixels and 1:4 to 4:1 is
    // accepted; these are the ones offered.
    "size": ["auto", "1024x1024", "1536x1024", "1024x1536", "1792x1024", "1024x1792", "2048x2048"]
  },
  "gemini": {
    // The conversational image models, which are a different set from
    // providerDefaults.gemini.image (that list drives the Imagen path).
    // gemini-3.1-flash-image is deprecated in favour of Nano Banana 2.1.
    "model": ["gemini-nano-banana-3", "gemini-nano-banana-2.1", "gemini-3-pro-image"]
    // aspect_ratio is deliberately absent: the accepted set has not been
    // verified against the API, and turning free-form prose into an enum
    // would remove ratios the model may well accept.
  }
};

// -------------------------------------------------------------------------
// TTS choices: the values of the TTS provider selector (#tts-provider), each
// naming the provider that speaks it and the registered model it sends. How a
// model is sent and how its text is prepared come from the model's entry
// (tts_family and the like), not from the choice. A value saved before a
// choice was renamed or retired names its successor with `alias`; a retired
// one also sets `retired`, and the page says so when it moves the value. Web Speech
// runs in the browser and sends no model.
// Read by Monadic::Utils::TtsProvider (Ruby) and tts-provider.js (browser).
// -------------------------------------------------------------------------
const ttsChoices = {
  "openai-audio": { "provider": "openai", "model": "gpt-audio-1.5" },
  "elevenlabs-v4": { "provider": "elevenlabs", "model": "eleven_v4" },
  "elevenlabs-v4-turbo": { "provider": "elevenlabs", "model": "eleven_v4_turbo" },
  "elevenlabs-v3": { "provider": "elevenlabs", "model": "eleven_v3" },
  "elevenlabs-multilingual": { "provider": "elevenlabs", "model": "eleven_multilingual_v2" },
  "elevenlabs-flash": { "provider": "elevenlabs", "model": "eleven_flash_v2_5" },
  "gemini-flash": { "provider": "gemini", "model": "gemini-3.8-flash-tts" },
  "gemini-flash-lite": { "provider": "gemini", "model": "gemini-3.8-flash-lite-tts" },
  "mistral": { "provider": "mistral", "model": "voxtral-mini-tts-3-0" },
  "mistral-3-1": { "provider": "mistral", "model": "voxtral-mini-tts-3-1" },
  "grok": { "provider": "xai", "model": "grok-tts" },
  "webspeech": { "provider": "webspeech", "model": null, "execution": "browser" },
  // Values saved by earlier versions
  "openai": { "alias": "openai-audio" },
  "elevenlabs": { "alias": "elevenlabs-flash" },
  "gemini": { "alias": "gemini-flash" },
  "web-speech": { "alias": "webspeech" },
  // Retired choices: a saved value moves to the successor with a notice
  "gemini-pro": { "alias": "gemini-flash", "retired": true },
  "openai-tts-4o": { "alias": "openai-audio", "retired": true },
  "openai-tts-hd": { "alias": "openai-audio", "retired": true },
  "openai-tts": { "alias": "openai-audio", "retired": true }
};

// Expose modelSpec globally for browser environment
if (typeof window !== 'undefined') {
  window.modelSpec = modelSpec;
  window.providerDefaults = providerDefaults;
  window.imageGenerationOptions = imageGenerationOptions;
  window.ttsChoices = ttsChoices;
  window.unsupportedProviders = unsupportedProviders;
  window.withheldTools = withheldTools;
}

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = modelSpec;
  // Non-enumerable so Object.keys(module.exports) still returns only model names
  Object.defineProperty(module.exports, 'providerDefaults', {
    value: providerDefaults,
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(module.exports, 'imageGenerationOptions', {
    value: imageGenerationOptions,
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(module.exports, 'ttsChoices', {
    value: ttsChoices,
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(module.exports, 'unsupportedProviders', {
    value: unsupportedProviders,
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(module.exports, 'withheldTools', {
    value: withheldTools,
    enumerable: false,
    configurable: true
  });
}
