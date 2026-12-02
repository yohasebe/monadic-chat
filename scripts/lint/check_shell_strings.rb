#!/usr/bin/env ruby
# frozen_string_literal: true

# Anti-pattern lint: commands built as shell strings.
#
# A command the Ruby server runs is an argv array (Monadic::Shell.exec,
# send_command with an Array, Open3 with several arguments): no shell reads
# it, so a value (a path, a name, a setting, something a model or a page
# wrote) is one argument whatever it holds, and free text goes on stdin.
# A shell string built from values, even escaped, is what produced the
# command injections this codebase has shipped. This lint fails on:
#
#   - Shellwords.escape / shellescape / join / shelljoin, String#shellescape,
#     Array#shelljoin and Monadic::Shell.escape (they exist only to splice
#     values into a shell string);
#   - backticks or %x with interpolation;
#   - system / exec / spawn / IO.popen / Open3.* given one string that is
#     not a fixed literal (a single string is read by a shell);
#   - a string with interpolation that holds "bash -c" or "sh -c";
#   - a command line (a string literal, or one built with interpolation or
#     .join) passed to send_command / capture_command / notebook_command /
#     run_bash_command, directly or (when built) through a local variable of
#     the same method;
#   - code built with interpolation and passed to run_code / send_code;
#   - Monadic::Shell.bash itself (the shell-form).
#
# The tools whose purpose is running a shell command (the model's own
# command line) are named in shell_strings.allow (path, the text of the
# line, why). An entry nothing matches fails the lint too, so the list never
# keeps a reason for code that is gone.

require 'pathname'
require 'prism'
require_relative 'scan_floor'

ROOT = Pathname.new(__dir__).join('..', '..').realpath
ALLOW_FILE = Pathname.new(__dir__).join('shell_strings.allow')

# Scan roots with the fewest files a scan of each may read (see scan_floor.rb).
# Floors sit below the number of files each root holds, so a misresolved
# root or a broken glob fails loudly; lower one when files are genuinely removed.
SCAN_ROOTS = {
  'docker/services/ruby/lib' => 330,
  'docker/services/ruby/scripts' => 10,
  'docker/services/ruby/apps' => 50
}.freeze
SCANNED = Hash.new(0)

ESCAPERS = %i[escape shellescape join shelljoin].freeze
SHELL_RUNNERS = %i[system exec spawn popen capture2 capture2e capture3 popen2 popen2e popen3
                   pipeline pipeline_r pipeline_w pipeline_rw pipeline_start].freeze
RUNNER_RECEIVERS = [nil, :Kernel, :IO, :Open3, :Process].freeze
COMMAND_TAKERS = %i[send_command capture_command notebook_command run_bash_command bash].freeze
CODE_TAKERS = %i[run_code send_code].freeze
SHELL_C = /\b(?:ba)?sh -c\b/

# Finds the shell strings of one file. Each finding is [line, what].
class ShellStrings < Prism::Visitor
  def self.find(source)
    finder = new
    Prism.parse(source).value.accept(finder)
    finder.found
  end

  attr_reader :found

  def initialize
    super
    @found = []
    @locals = [{}]
  end

  def visit_def_node(node)
    @locals.push(built_locals(node))
    super
  ensure
    @locals.pop
  end

  def visit_call_node(node)
    check_escaper(node)
    check_runner(node)
    check_taker(node)
    super
  end

  def visit_interpolated_x_string_node(node)
    add(node, 'backticks with interpolation')
    super
  end

  def visit_interpolated_string_node(node)
    text = node.parts.grep(Prism::StringNode).map(&:unescaped).join
    add(node, 'a "bash -c" string with interpolation') if text.match?(SHELL_C)
    super
  end

  private

  def add(node, what)
    @found << [node.location.start_line, what]
  end

  def const_name(node)
    case node
    when Prism::ConstantReadNode then node.name
    when Prism::ConstantPathNode then node.name
    end
  end

  def check_escaper(node)
    receiver = const_name(node.receiver)
    if ESCAPERS.include?(node.name) && receiver == :Shellwords
      add(node, "Shellwords.#{node.name}")
    elsif %i[shellescape shelljoin].include?(node.name) && node.receiver
      add(node, node.name.to_s)
    elsif node.name == :escape && receiver == :Shell
      add(node, 'Shell.escape')
    end
  end

  def check_runner(node)
    return unless SHELL_RUNNERS.include?(node.name)
    return unless RUNNER_RECEIVERS.include?(node.receiver && const_name(node.receiver))
    return if node.receiver.nil? && node.name == :exec && keywords_only?(node)

    positional = positional_args(node)
    positional.shift if positional.first.is_a?(Prism::HashNode) # an env hash first
    return unless positional.size == 1

    arg = positional.first
    return if arg.is_a?(Prism::ArrayNode) || arg.is_a?(Prism::SplatNode) || arg.is_a?(Prism::StringNode)

    add(node, "#{node.name} with one string (read by a shell)")
  end

  def check_taker(node)
    if node.name == :bash && const_name(node.receiver) == :Shell
      add(node, 'Shell.bash (the shell-form)')
      return
    end
    if COMMAND_TAKERS.include?(node.name) && node.name != :bash
      arg = keyword(node, :command) || positional_args(node).first
      if built?(arg)
        add(node, "#{node.name} given a command line built from values")
      elsif arg.is_a?(Prism::StringNode)
        add(node, "#{node.name} given a command line (pass an argv)")
      end
    elsif CODE_TAKERS.include?(node.name)
      add(node, "#{node.name} given code built from values") if built?(keyword(node, :code))
    end
  end

  # Whether a command or code argument is built from values: a string with
  # interpolation, a .join, or a local variable of this method assigned one.
  def built?(arg)
    case arg
    when Prism::InterpolatedStringNode, Prism::InterpolatedXStringNode then true
    when Prism::CallNode then arg.name == :join
    when Prism::LocalVariableReadNode then @locals.last.fetch(arg.name, false)
    else false
    end
  end

  # The local variables of a method that are ever assigned a built value.
  def built_locals(def_node)
    locals = Hash.new(false)
    walk(def_node.body) do |n|
      next unless n.is_a?(Prism::LocalVariableWriteNode) || n.is_a?(Prism::LocalVariableOperatorWriteNode)

      locals[n.name] ||= value_built?(n.value)
    end
    locals
  end

  def value_built?(value)
    case value
    when Prism::InterpolatedStringNode, Prism::InterpolatedXStringNode then true
    when Prism::CallNode then value.name == :join
    when Prism::IfNode, Prism::UnlessNode, Prism::CaseNode, Prism::BeginNode, Prism::ParenthesesNode,
         Prism::StatementsNode, Prism::ElseNode, Prism::WhenNode
      found = false
      walk(value) { |n| found ||= n.is_a?(Prism::InterpolatedStringNode) }
      found
    else false
    end
  end

  def walk(node, &block)
    return unless node

    yield node
    node.compact_child_nodes.each { |child| walk(child, &block) }
  end

  def positional_args(node)
    (node.arguments&.arguments || []).reject { |a| a.is_a?(Prism::KeywordHashNode) || a.is_a?(Prism::BlockArgumentNode) }
  end

  def keywords_only?(node)
    args = node.arguments&.arguments || []
    !args.empty? && args.all? { |a| a.is_a?(Prism::KeywordHashNode) }
  end

  def keyword(node, name)
    hash = (node.arguments&.arguments || []).find { |a| a.is_a?(Prism::KeywordHashNode) }
    pair = hash&.elements&.find { |el| el.is_a?(Prism::AssocNode) && el.key.is_a?(Prism::SymbolNode) && el.key.unescaped == name.to_s }
    pair&.value
  end
end

def load_allow
  ALLOW_FILE.readlines(chomp: true).each_with_index.filter_map do |line, idx|
    next if line.strip.empty? || line.start_with?('#')

    path, text, why = line.split(' | ', 3).map(&:strip)
    abort "[lint:shell_strings] #{ALLOW_FILE.basename}:#{idx + 1}: needs path | text | why" unless why && !why.empty?

    { path: path, text: text, why: why, line: idx + 1, used: 0 }
  end
end

def each_target_file
  return enum_for(:each_target_file) unless block_given?

  SCAN_ROOTS.each_key do |rel_root|
    Dir.glob(ROOT.join(rel_root, '**', '*.{rb,rake}')).sort.each do |path|
      next unless File.file?(path)

      SCANNED[rel_root] += 1
      yield Pathname.new(path)
    end
  end
end

allow = load_allow
violations = []
each_target_file do |path|
  rel = path.relative_path_from(ROOT).to_s
  source = File.read(path, encoding: 'UTF-8', invalid: :replace, undef: :replace, replace: '?')
  lines = source.lines
  ShellStrings.find(source).uniq.each do |line_no, what|
    text = lines[line_no - 1].to_s
    entry = allow.find { |e| e[:path] == rel && text.include?(e[:text]) }
    if entry
      entry[:used] += 1
    else
      violations << "  #{rel}:#{line_no}: #{what}: #{text.strip[0, 110]}"
    end
  end
end

exit 1 unless ScanFloor.met?('lint:shell_strings', SCANNED, SCAN_ROOTS)

unused = allow.select { |e| e[:used].zero? }
unless unused.empty?
  puts "[lint:shell_strings] #{unused.size} entr#{unused.size == 1 ? 'y' : 'ies'} in #{ALLOW_FILE.basename} match nothing:"
  unused.each { |e| puts "  #{ALLOW_FILE.basename}:#{e[:line]}: #{e[:path]} | #{e[:text]}" }
end

if violations.empty? && unused.empty?
  puts '[lint:shell_strings] OK — every command is an argv, apart from the allow list.'
  exit 0
end

unless violations.empty?
  puts "[lint:shell_strings] #{violations.size} shell string(s) not in #{ALLOW_FILE.basename}:"
  puts violations
  puts ''
  puts 'Pass the command as an argv array (Monadic::Shell.exec, send_command with an Array) and'
  puts 'free text on stdin. Only a tool whose purpose is running a shell command goes in the allow list.'
end
exit 1
