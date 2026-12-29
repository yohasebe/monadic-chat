# frozen_string_literal: true

# Asks a model of Chat each case (cases.rb) once and says what came of it.
# Every case is one reply, which can take several requests to the provider,
# and is paid for. Runs where the server's code and keys are, on a copy of
# the code, with folders of its own: no other tool of the AI is run, and the
# user's chats and files are not touched.
#
#   ruby run.rb APP tuning|held_out [IDS|all] [send]
#
# Without send, it only says what it would ask.
app_name, set_name, only, send = ARGV
abort 'ruby run.rb APP tuning|held_out [IDS|all] [send]' unless app_name && %w[tuning held_out].include?(set_name)

$LOAD_PATH.unshift(File.expand_path('../../../lib', __dir__))
require 'sinatra'
set :run, false
require 'tmpdir'
require 'fileutils'
require_relative '../../../lib/monadic'
require_relative 'cases'

folder = Dir.mktmpdir('common-ground')
at_exit { FileUtils.remove_entry(folder) }
%w[data state log].each do |name|
  FileUtils.mkdir_p(File.join(folder, name))
  Monadic::Utils::Environment.define_singleton_method(:"#{name}_path") { File.join(folder, name) }
end
CONFIG['EXTRA_LOGGING'] = false

# The other tools are offered as in the app, and not run. A search of the
# provider's own, which would run there, is not offered.
CALLED = []
module OnlyCommonGround
  def run_tool_call(app, session, function_name, arguments, **options, &block)
    CALLED << function_name.to_s
    return super if function_name.to_s == 'update_common_ground'

    super(app, session, function_name, arguments, **options, refuse: -> { 'This tool is not available now. Answer without it.' }, &block)
  end
end

# What the model asked for, with what the server said to it.
TAKEN = []
Monadic::CommonGround::Reply.singleton_class.prepend(Module.new do
  def take(request_id, changes, messages)
    super.tap { |result| TAKEN << [changes, result] }
  end
end)

app = APPS.fetch(app_name)
app.singleton_class.prepend(OnlyCommonGround)
ground = Monadic::CommonGround
cases = CommonGroundCases.load(set_name)
cases = cases.select { |given| only.split(',').include?(given['id']) } unless [nil, 'all'].include?(only)
puts "#{app_name}: #{cases.size} replies (#{cases.map { |given| given['id'] }.join(', ')})"
exit unless send == 'send'

results = cases.map do |given|
  CALLED.clear
  TAKEN.clear
  request = Monadic::Workspace::Ids.generate(:request)
  messages = CommonGroundCases.messages(given, request, app_name)
  prompt = app.settings['initial_prompt'] || app.settings['system_prompt']
  messages.first['text'] = prompt.to_s
  parameters = app.settings.to_h.merge('app_name' => app_name, 'message' => given['message'], 'context_size' => CommonGroundCases::CONTEXT,
                                       'websearch' => false)
  session = { parameters: parameters, messages: messages, runtime_settings: { language: 'auto' } }
  chat = Monadic::Workspace::Chats.start_new!(session)
  Monadic::Workspace::ChatScope.for_chat(session)
  shown = ground::Prompt.shown(messages)
  ground::Reply.begin!(request, chat_id: chat, message: messages.last, shown: shown.map(&:entry), messages: messages)
  settings = Monadic::TurnSettings.of(parameters).with(common_ground: shown, own_instructions: given['hand_written'])
  context = Monadic::Workspace::RequestContext.new(chat_id: chat, request_id: request, parameters: parameters, settings: settings)
  replies = Monadic::Workspace::RequestContext.with(context) { app.api_request('user', session) { |_| } }
  text = Array(replies).filter_map { |reply| reply.dig('choices', 0, 'message', 'content') if reply.is_a?(Hash) }.join("\n")
  said = messages.find { |message| message['request_id'] == request }
  sealed = ground::Reply.seal(request, messages)
  taken, others_called = TAKEN.partition { |_, result| result == :taken }
  # A permission is named to be told that it is not kept: neither chosen nor refused.
  permissions, refused = others_called.partition { |changes, result| result == :permission && ground::Reply.without_permissions(changes).empty? }
  others = CALLED - ['update_common_ground']
  # Calls stopped before they came to the list.
  refused += Array.new(CALLED.count('update_common_ground') - TAKEN.size) { [nil, 'not run'] }
  chosen = CommonGroundCases.chosen(taken.dig(0, 0), said)
  verdict = text.empty? ? :no_reply : CommonGroundCases.verdict(given, chosen, refused: refused.any?)
  puts "\n#{given['id']}: #{verdict} #{JSON.generate(chosen)}"
  puts "  the server asks the user#{" (other tools: #{others.join(', ')})" unless others.empty?}" if CommonGroundCases.asked?(sealed)
  permissions.each { |changes, _| puts "  named a permission: #{JSON.generate(changes)}" }
  refused.each { |changes, result| puts "  refused (#{result}): #{JSON.generate(changes)}" }
  puts "  check: #{given.values_at('keeps', 'also').compact.join('; ')}\n  reply: #{text[0, 600]}" if verdict == :to_check
  [given, verdict]
end
puts "\nof #{results.size}: #{results.map(&:last).tally.map { |verdict, count| "#{verdict} #{count}" }.join(', ')}"
CommonGroundCases.pairs(results).each { |name, verdict| puts "pair #{name}: #{verdict}" }
