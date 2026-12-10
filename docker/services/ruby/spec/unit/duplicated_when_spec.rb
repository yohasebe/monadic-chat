# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'tempfile'

# A `when` that repeats an earlier value of the same `case` never runs. Ruby's
# compiler names each one, so the files are compiled and its warnings read.
RSpec.describe 'when clauses' do
  root = File.expand_path('../..', __dir__)

  def compile_warnings(path)
    stderr = $stderr
    verbose = $VERBOSE
    $stderr = StringIO.new
    $VERBOSE = true
    RubyVM::InstructionSequence.compile_file(path)
    $stderr.string
  ensure
    $stderr = stderr
    $VERBOSE = verbose
  end

  def repeated(path)
    compile_warnings(path).lines.grep(/'when' clause .* duplicates/)
  end

  it 'reports a clause that repeats an earlier one' do
    Tempfile.create(['repeated', '.rb']) do |file|
      file.write(%(case x\nwhen "A" then 1\nwhen "B" then 2\nwhen "A" then 3\nend\n))
      file.flush
      expect(repeated(file.path).size).to eq(1)
    end
  end

  it 'has none in lib and apps' do
    files = Dir[File.join(root, '{lib,apps}', '**', '*.rb')]
    expect(files.size).to be > 100
    found = files.flat_map { |path| repeated(path) }
    expect(found).to eq([])
  end
end
