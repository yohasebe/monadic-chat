# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"
require "tmpdir"

# The apps as the server loads them, in a home with apps of the user.
RSpec.describe "Apps loaded from the folder of the user" do
  let(:home) { Dir.mktmpdir("apps-loading-spec") }
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:program) do
    <<~RUBY
      require "sinatra"
      set :run, false
      require "rack/session/pool"
      require "async/websocket/adapters/rack"
      require File.join(Dir.pwd, "lib/monadic")
      others = APPS.keys.reject { |name| MonadicDSL::BuiltInApps.include?(name) }
      puts "not built in: \#{others.sort.join(',')} of \#{APPS.size > others.size}"
      $stdout.flush
      exit!(0)
    RUBY
  end

  after { FileUtils.rm_rf(home) }

  def app_file(name, **settings)
    folder = File.join(home, "monadic", "data", "apps", name)
    FileUtils.mkdir_p(folder)
    lines = settings.map { |key, value| "  #{key} #{value.inspect}\n" }.join
    File.write(File.join(folder, "#{name}.mdsl"),
               "app \"#{name}\" do\n  description \"x\"\n#{lines}  system_prompt \"x\"\n  llm { provider \"ollama\" }\nend\n")
  end

  it "counts all but those as the ones of Monadic Chat, and a name one of those takes as the user's" do
    FileUtils.mkdir_p(%w[config log].map { |name| File.join(home, "monadic", name) })
    FileUtils.touch(File.join(home, "monadic", "config", "env"))
    app_file("LoadedOfUser")
    app_file("LoadedUnderAName", app_name: "ChatOpenAI")
    env = { "HOME" => home, "MONADIC_LOAD_USER_CODE" => "true" }
    out, = Open3.capture2e(env, RbConfig.ruby, "-e", program, chdir: root)
    expect(out.lines.grep(/\Anot built in/).map(&:chomp)).to eq(["not built in: ChatOpenAI,LoadedOfUser of true"]), out[-2000..] || out
  end
end
