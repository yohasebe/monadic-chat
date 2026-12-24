# frozen_string_literal: true

# Code Interpreter's own tools: the code agents of the providers that have
# one. The apps are Chat of the same provider with these added
# (include_modules).

require_relative '../../lib/monadic/agents/openai_code_agent'
require_relative '../../lib/monadic/agents/grok_code_agent'

module CodeInterpreterOpenAITools
  include MonadicHelper
  include Monadic::Agents::OpenAICodeAgent

  def openai_code_agent(task:, current_code: nil, error_context: nil)
    prompt = build_openai_code_prompt(task: task, current_code: current_code, error_context: error_context)
    # Complex algorithms take longer than the agent's usual limit.
    call_openai_code(prompt: prompt, app_name: "CodeInterpreter", timeout: 360)
  end
end

module CodeInterpreterGrokTools
  include MonadicHelper
  include Monadic::Agents::GrokCodeAgent

  def grok_code_agent(task:, current_code: nil, error_context: nil)
    prompt = build_grok_code_prompt(task: task, current_code: current_code, error_context: error_context)
    # Complex algorithms take longer than the agent's usual limit.
    call_grok_code(prompt: prompt, app_name: "CodeInterpreterGrok", timeout: 360)
  end
end
