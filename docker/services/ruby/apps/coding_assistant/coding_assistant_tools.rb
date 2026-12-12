# Coding Assistant's own tools: the code agents of the providers that
# have one. The apps are Chat of the same provider with these added
# (include_modules).

require_relative '../../lib/monadic/agents/openai_code_agent'
require_relative '../../lib/monadic/agents/grok_code_agent'

module CodingAssistantTools
  include MonadicHelper
  include MonadicSharedTools::FileOperations
  include Monadic::Agents::OpenAICodeAgent

  def openai_code_agent(task:, context: nil, files: nil)
    prompt = build_openai_code_prompt(task: task, context: context, files: files)
    call_openai_code(prompt: prompt, app_name: "CodingAssistant")
  end
end

module CodingAssistantGrokTools
  include MonadicHelper
  include Monadic::Agents::GrokCodeAgent

  def grok_code_agent(task:, context: nil, files: nil)
    prompt = build_grok_code_prompt(task: task, context: context, files: files)
    call_grok_code(prompt: prompt, app_name: "CodingAssistantGrok")
  end
end
