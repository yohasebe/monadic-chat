# frozen_string_literal: true

# AutoForge's own tools: the code agent of the app's provider writes
# applications into projects of the chat. The apps are Chat of the same
# provider with these added (include_modules).

require 'json'
require_relative 'auto_forge_projects'
require_relative 'auto_forge_writer'
require_relative 'auto_forge_page_check'
require_relative '../../lib/monadic/shared_tools/workbench_tools'
require_relative '../../lib/monadic/agents/openai_code_agent'
require_relative '../../lib/monadic/agents/claude_code_agent'
require_relative '../../lib/monadic/agents/grok_code_agent'

# What the tools do, whatever the provider: each provider's module adds
# forge_code(prompt), its own code agent.
module AutoForgeTools
  include MonadicHelper

  FORGE_KINDS = %w[web cli].freeze
  FORGE_UNCHECKED = 'The page has not been opened yet: call debug_application now, before you present it.'
  FORGE_FAILURES = [AutoForge::Projects::Refused, AutoForge::Writer::Failed,
                    Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError].freeze
  FORGE_FILE = /\A[\p{L}\p{N}_][\p{L}\p{N}_ .-]{0,99}\z/

  # A new project, or the newest one called name changed.
  def generate_application(name: nil, kind: nil, request: nil, start_over: false, workbench: nil)
    return "❌ Give the application's name." if name.to_s.strip.empty?
    return '❌ Say in request what the application is to do, or what to change.' if request.to_s.strip.empty?

    there = start_over.to_s == 'true' ? nil : AutoForge::Projects.find(name)
    refusal = forge_refusal(there, kind.to_s)
    return "❌ #{refusal}" if refusal

    writer = AutoForge::Writer.new(method(:forge_code))
    project = there ? writer.change(there, request) : writer.create(name: name, kind: kind.to_s, request: request)
    forge_told(project, project.main, workbench, done: there ? 'changed' : 'made')
  rescue *FORGE_FAILURES => e
    "❌ #{forge_reason(e)} #{there ? 'The application is as it was.' : 'Nothing was made.'}"
  end

  def list_projects
    projects = AutoForge::Projects.all
    return 'This chat has no projects yet.' if projects.empty?

    JSON.generate(projects.map do |project|
      { 'name' => project.title, 'folder' => AutoForge::Projects.relative(project.path),
        'kind' => project.kind, 'files' => Dir.children(project.path).reject { |file| file.start_with?('.') }.sort }
    end)
  rescue *FORGE_FAILURES => e
    "❌ #{forge_reason(e)}"
  end

  # A file that goes with a script (a README, settings, a dependency list).
  def add_project_file(name: nil, file_name: nil, instructions: nil, workbench: nil)
    project = forge_project(name)
    return "❌ #{forge_none(name)}" unless project
    return '❌ A web application is one file; other files go with command-line tools only.' if project.web?
    return '❌ Give file_name as a plain file name, without a folder.' unless file_name.to_s.match?(FORGE_FILE)
    return "❌ #{file_name} would make it a web application. Give another name." if file_name.casecmp?(AutoForge::Projects::PAGE)
    return "❌ #{file_name} is the script itself: change it with generate_application." if file_name.casecmp?(project.main.to_s)
    return "❌ #{file_name} would be taken for the script. Give another name." if AutoForge::Projects.as_script?(project, file_name)
    return '❌ Say in instructions what the file is to hold.' if instructions.to_s.strip.empty?

    AutoForge::Writer.new(method(:forge_code)).add(project, file_name, instructions.to_s)
    forge_told(project, file_name, workbench, done: 'added')
  rescue *FORGE_FAILURES => e
    "❌ #{forge_reason(e)} The file was not written."
  end

  # Opens the page of a web project in the browser container. The picture
  # goes on the work screen, where the model can look at it.
  def debug_application(name: nil, workbench: nil)
    project = forge_project(name)
    return "❌ #{forge_none(name)}" unless project
    return '❌ Only web applications are opened in the browser. Run a script with the code tools.' unless project.web?

    found = AutoForge::PageCheck.new { |command| send_command(command: command, container: 'python', success: '', success_with_output: '', log: false) }
                                .call(project.file)
    picture = found.delete(:screenshot)
    AutoForge::Projects.made(picture) if picture
    shown = picture && MonadicSharedTools::WorkbenchTools.show_file(picture.to_s, workbench)
    JSON.generate(found.merge(project: project.title, folder: project.name, screenshot: forge_shown(shown)).compact)
  rescue AutoForge::PageCheck::Unavailable => e
    "❌ The page was not checked: #{e.message} The application itself is saved."
  rescue *FORGE_FAILURES => e
    "❌ #{forge_reason(e)}"
  end

  private

  # Why there (the project of the name given, or nil) is neither changed nor
  # made, or nil.
  def forge_refusal(there, kind)
    return (FORGE_KINDS.include?(kind) ? nil : "kind is one of: #{FORGE_KINDS.join(', ')}.") unless there
    return "It cannot be told which file of #{there.title} is its script. Change the file with edit_file_in_shared_folder, or build it anew with start_over." unless there.main
    return if kind.empty? || kind == there.kind

    "#{there.title} is there already, as a #{there.kind} application. Leave kind out to change it, or give start_over to build another."
  end

  def forge_project(name)
    name.to_s.strip.empty? ? AutoForge::Projects.all.first : AutoForge::Projects.find(name)
  end

  def forge_none(name)
    name.to_s.strip.empty? ? 'This chat has no projects yet.' : "This chat has no project called #{name}. See list_projects."
  end

  # The result of a file written: where it is, and whether it is shown.
  def forge_told(project, file, workbench, done:)
    path = AutoForge::Projects.relative(project.file(file))
    told = { status: done, project: project.title, folder: project.name, file: path,
             work_screen: forge_shown(MonadicSharedTools::WorkbenchTools.show_file(path, workbench)) }
    told[:next] = FORGE_UNCHECKED if project.web?
    JSON.generate(told)
  end

  # What the work screen said, as data where it is data.
  def forge_shown(said)
    said && JSON.parse(said)
  rescue JSON::ParserError
    said
  end

  def forge_reason(error)
    error.is_a?(SystemCallError) ? "A file could not be written or read (#{error.class.name.split('::').last})." : error.message
  end
end

module AutoForgeOpenAITools
  include AutoForgeTools
  include Monadic::Agents::OpenAICodeAgent

  def forge_code(prompt)
    tab = Thread.current[:websocket_session_id]
    # The agent tells how far it is only to a block.
    call_openai_code(prompt: prompt, app_name: 'AutoForgeOpenAI') do |fragment|
      WebSocketHelper.send_progress_fragment(fragment, tab) if defined?(WebSocketHelper)
    end
  end
end

module AutoForgeClaudeTools
  include AutoForgeTools
  include Monadic::Agents::ClaudeCodeAgent

  # A whole page is long, and the thinking counts too.
  MAX_TOKENS = 32_000

  def forge_code(prompt)
    call_claude_code(prompt: prompt, app_name: 'AutoForgeClaude', max_tokens: MAX_TOKENS)
  end
end

module AutoForgeGrokTools
  include AutoForgeTools
  include Monadic::Agents::GrokCodeAgent

  def forge_code(prompt)
    call_grok_code(prompt: prompt, app_name: 'AutoForgeGrok', timeout: 900)
  end
end
