# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

# An app file that cannot be loaded is left out, with its error; the others
# are loaded.
RSpec.describe MonadicDSL::Loader do
  around do |example|
    was = $MONADIC_LOADING_ERRORS
    $MONADIC_LOADING_ERRORS = []
    Dir.mktmpdir("broken-app-spec") { |dir| @dir = dir; example.run }
  ensure
    $MONADIC_LOADING_ERRORS = was
  end

  def load_file(name, text)
    file = File.join(@dir, name)
    File.write(file, text)
    allow_any_instance_of(described_class).to receive(:warn)
    allow(described_class).to receive(:warn)
    described_class.load(file)
  end

  {
    "raises" => "raise 'the reason'", "names nothing known" => "the_reason",
    "cannot be read as Ruby" => "llm { the_reason", "loads what is not there" => "require 'the_reason'"
  }.each do |what, line|
    it "leaves out an app file that #{what}, in both kinds" do
      %w[mdsl rb].each do |kind|
        $MONADIC_LOADING_ERRORS.clear
        expect(load_file("broken.#{kind}", "app \"BrokenApp\" do\n  #{line}\nend\n")).to be_nil
        expect($MONADIC_LOADING_ERRORS.map { |error| error[:app] }).to eq(["broken"])
        expect($MONADIC_LOADING_ERRORS.first[:error]).to match(/the.reason/)
      end
    end
  end

  it "leaves out only the one that fails of the apps waiting for an app" do
    allow(MonadicDSL).to receive(:warn)
    { "BrokenWaiting" => "  raise 'the reason'\n", "WholeWaiting" => "" }.each do |name, line|
      load_file("#{name}.mdsl", "app \"#{name}\" do\n  based_on \"BaseOfWaiting\"\n#{line}end\n")
    end
    base = "app \"BaseOfWaiting\" do\n  description \"x\"\n  system_prompt \"x\"\n  llm { provider \"openai\" }\nend\n"
    expect(load_file("base.mdsl", base)).not_to be_nil
    expect($MONADIC_LOADING_ERRORS.map { |error| error[:app] }).to eq(["BrokenWaiting"])
    expect(MonadicDSL::DEFINITIONS.keys).to include("BaseOfWaiting", "WholeWaiting")
    expect(MonadicDSL::DEFINITIONS.keys).not_to include("BrokenWaiting")
  end
end
