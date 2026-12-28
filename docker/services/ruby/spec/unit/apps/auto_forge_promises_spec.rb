# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../support/mdsl_source"
require_relative "../../../apps/auto_forge/auto_forge_tools"
require_relative "../../../lib/monadic/utils/websocket/message_editor"

# What AutoForge promises for each provider, through the tools the model
# calls: only the code agent is replaced.
RSpec.describe "AutoForge, from the tool to the file" do
  agents = {
    "openai" => { app: "AutoForgeOpenAI", call: :call_openai_code },
    "claude" => { app: "AutoForgeClaude", call: :call_claude_code },
    "grok" => { app: "AutoForgeGrok", call: :call_grok_code }
  }

  around do |example|
    Dir.mktmpdir("autoforge-promises-") do |dir|
      @data = File.join(dir, "data")
      @state = File.join(dir, "state")
      FileUtils.mkdir_p([@data, @state])
      @data = File.realpath(@data)
      example.run
    end
  end

  let(:made) { Monadic::Workbench::Made }
  let(:chat) { Monadic::Workspace::Ids.generate(:chat) }
  let(:session) { { Monadic::Workspace::Chats::SESSION_KEY => chat, messages: [] } }
  let(:editor) { Class.new { include WebSocketHelper }.new }

  before do
    WebSocketHelper::Replies.reset!
    Monadic::Workbench::Shown.reset!
    made.reset!
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@data)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(@state)
    allow(AutoForge::Projects).to receive(:current_chat).and_return({ id: chat, epoch: 1 })
  end

  after { Monadic::Workspace::Ledger.clear_unsettled! }

  # A running reply, as the server runs a tool for it.
  def reply
    request_id = Monadic::Workspace::Ids.generate(:request)
    handle, = WebSocketHelper::Replies.open(request_id: request_id, chat_id: chat, tab: "tab-1", generation: 1)
    handle.attach(Thread.current)
    handle.begin!
    allow(Monadic::Workspace::RequestContext).to receive(:current).and_return(Struct.new(:request_id).new(request_id))
    request_id
  end

  # The message of the reply request_id, with what it made and changed.
  def message(request_id, mid)
    { "mid" => mid, "role" => "assistant", "workbench_made" => made.seal(request_id),
      made::REVISIONS_KEY => made.seal_revisions(request_id) }
  end

  def page(body, css: "")
    "<!DOCTYPE html>\n<html>\n<head><style>\n#{css}\n</style></head>\n<body>#{body}</body>\n</html>"
  end

  def projects
    Dir.glob(File.join(@data, "conversations", "*", "auto_forge", "*")).sort
  end

  agents.each do |provider, own|
    describe provider do
      let(:app) do
        MdslSource.load(File.expand_path("../../../apps/auto_forge/auto_forge_#{provider}.mdsl", __dir__))
        Object.const_get(own[:app]).new
      end
      let(:asked) { [] }

      # The code agents of the other providers are never called.
      before do
        agents.each_value do |agent|
          next if agent == own

          allow(app).to receive(agent[:call]) { raise "another provider's code agent was called" }
        end
      end

      def whole(code)
        { success: true, code: "#{code}\n#{AutoForge::Writer::END_LINE}\n" }
      end

      def write_with(call, code)
        allow(app).to receive(call) do |prompt:, **|
          asked << prompt
          whole(code)
        end
      end

      def build(name, request: "Count things", kind: "web", **more)
        app.generate_application(name: name, request: request, kind: kind, **more)
      end

      def file(name = "index.html", project: projects.first)
        File.join(project, name)
      end

      def edit(old, new)
        "<<<<<<< SEARCH\n#{old}\n=======\n#{new}\n>>>>>>> REPLACE\n"
      end

      it "writes a web application as one file of the chat, from the request" do
        reply
        write_with(own[:call], "Here it is:\n```html\n#{page('one')}\n```")
        told = JSON.parse(build("Counter", request: "Count the sheep"))
        expect(told).to include("status" => "made", "project" => "Counter")
        expect(File.join(@data, told["file"])).to eq(file)
        expect(told["next"]).to include("not been opened", "debug_application")
        expect(asked).to contain_exactly(include("Count the sheep"))
        expect(Dir.children(projects.first)).to eq(["index.html"])
        expect(File.read(file)).to eq("#{page('one')}\n")
      end

      it "changes the application of the same name, by parts or as a whole, and gives the agent the page there is" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        write_with(own[:call], edit("<body>one</body>", "<body>two</body>"))
        expect(JSON.parse(build("counter", kind: nil))).to include("status" => "changed")
        expect(asked.last).to include("<body>one</body>")
        expect(File.read(file)).to eq("#{page('two')}\n")

        write_with(own[:call], page("three"))
        build("Counter")
        expect(projects.length).to eq(1)
        expect(File.read(file)).to eq("#{page('three')}\n")
      end

      it "takes a whole page for a page, also with lines that begin as those of a diff do and with fences in it" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        changed = page("<pre>\n- first\n+ second\n---\n```\ncode\n```\n</pre>", css: ":root {\n--accent: #234;\n}")
        write_with(own[:call], changed)
        build("Counter")
        expect(File.read(file)).to eq("#{changed}\n")
      end

      it "asks for the whole page when the parts named are not in it" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        answers = [edit("<body>other</body>", "<body>x</body>"), page("two")]
        allow(app).to receive(own[:call]) { whole(answers.shift) }
        expect(JSON.parse(build("Counter"))).to include("status" => "changed")
        expect(File.read(file)).to eq("#{page('two')}\n")
      end

      it "makes another project of the same name when a fresh start is asked for" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        allow(Time).to receive(:now).and_return(Time.now + 5)
        write_with(own[:call], page("fresh"))
        build("Counter", start_over: true)
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('one')}\n", "#{page('fresh')}\n"])
      end

      it "leaves the application as it was when the agent fails, or its page is cut off or without change" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        two = edit("<body>one</body>", "<body>two</body>")
        [{ success: false, error: "no answer" }, nil, whole(page("two").delete_suffix("</html>")), whole(edit("</html>", "")),
         whole(page("one")), { success: true, code: page("two") }, { success: true, code: two },
         whole("#{two}<<<<<<< SEARCH\n</html>\n======="),
         { success: true, code: page("<script>const end = '</html>'; const cut") }].each do |answer|
          allow(app).to receive(own[:call]).and_return(answer)
          expect(build("Counter")).to start_with("❌").and include("as it was")
          expect(File.read(file)).to eq("#{page('one')}\n")
        end
      end

      it "makes no project when nothing whole was written" do
        reply
        write_with(own[:call], "<!DOCTYPE html>\n<html><body>cut")
        expect(build("Counter")).to start_with("❌").and include("Nothing was made")
        write_with(own[:call], "I cannot do that.")
        expect(build("Counter", kind: "cli")).to start_with("❌")
        expect(build("Counter", kind: "other")).to include("kind")
        expect(projects).to eq([])
      end

      it "writes a command-line tool that can be run, changes it in place, and adds a file to it" do
        reply
        write_with(own[:call], "```python\n#!/usr/bin/env python3\nprint('one')\n```")
        build("Line Counter", kind: "cli")
        script = file("line_counter.py")
        expect(File.executable?(script)).to be(true)

        write_with(own[:call], edit("print('one')", "print('two')"))
        build("Line Counter", kind: nil)
        expect(File.read(script)).to eq("#!/usr/bin/env python3\nprint('two')\n")
        expect(File.executable?(script)).to be(true)

        write_with(own[:call], "# Lines\n\n```sh\n./line_counter.py\n```")
        told = JSON.parse(app.add_project_file(name: "Line Counter", file_name: "README.md", instructions: "How to use it"))
        expect(told).to include("status" => "added")
        expect(asked.last).to include("print('two')", "How to use it")
        expect(File.read(file("README.md"))).to eq("# Lines\n\n```sh\n./line_counter.py\n```\n")
        expect(JSON.parse(app.list_projects)).to contain_exactly(include("name" => "Line Counter", "kind" => "cli",
                                                                          "files" => ["README.md", "line_counter.py"]))
      end

      it "takes the end line inside a fence too, and keeps it out of the file" do
        reply
        allow(app).to receive(own[:call]).and_return({ success: true, code: "```html\n#{page('one')}\n#{AutoForge::Writer::END_LINE}\n```" })
        build("Counter")
        expect(File.read(file)).to eq("#{page('one')}\n")
      end

      it "takes the end line as a comment or a string of the script too" do
        script = "#!/usr/bin/env python3\nprint('one')\n"
        line = AutoForge::Writer::END_LINE
        reply
        ["\n\"\"\"\n#{line}\n\"\"\"", "# #{line}", "// #{line}", "/* #{line} */", "<!-- #{line} -->\n"].each_with_index do |last, index|
          allow(app).to receive(own[:call]).and_return({ success: true, code: "#{script}#{last}" })
          told = JSON.parse(build("Tool #{index}", kind: "cli"))
          expect(File.read(File.join(@data, told["file"]))).to eq(script), last
        end
      end

      it "leaves the quotes that close the last string of the script" do
        reply
        %w[''' """].each_with_index do |quotes, index|
          script = "#!/usr/bin/env python3\nUSAGE = #{quotes}\nhelp\n#{quotes}\n"
          write_with(own[:call], script.chomp)
          told = JSON.parse(build("Quoted #{index}", kind: "cli"))
          expect(File.read(File.join(@data, told["file"]))).to eq(script)
        end
      end

      it "keeps a script and the files beside it when an answer about them was cut off" do
        reply
        write_with(own[:call], "#!/bin/sh\necho one\n")
        build("Tool", kind: "cli")
        write_with(own[:call], "# Tool")
        app.add_project_file(name: "Tool", file_name: "README.md", instructions: "x")
        allow(app).to receive(own[:call]).and_return({ success: true, code: "#!/bin/sh\nif true; then" })
        expect(build("Tool", kind: nil)).to start_with("❌")
        expect(app.add_project_file(name: "Tool", file_name: "README.md", instructions: "x")).to start_with("❌")
        expect([file("tool.sh"), file("README.md")].map { |path| File.read(path) }).to eq(["#!/bin/sh\necho one\n", "# Tool\n"])
      end

      it "gives the agent the file there is when one beside the script is written again" do
        reply
        write_with(own[:call], "#!/bin/sh\necho one\n")
        build("Tool", kind: "cli")
        File.write(file("README.md"), "A note of the user's.")
        write_with(own[:call], "new")
        app.add_project_file(name: "Tool", file_name: "README.md", instructions: "x")
        expect(asked.last).to include("A note of the user's.")
        expect(app.add_project_file(name: "Tool", file_name: "README.md", instructions: " ")).to start_with("❌")
        expect(app.add_project_file(name: "Tool", file_name: "Tool.py", instructions: "x")).to start_with("❌")
      end

      it "does not put what it wrote over what the user changed meanwhile" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        allow(app).to receive(own[:call]) do
          File.write(file, page("mine"))
          whole(page("two"))
        end
        expect(build("Counter")).to start_with("❌").and include("was changed while")
        expect(File.read(file)).to eq(page("mine"))
      end

      it "changes nothing it cannot keep, and makes nothing for a reply that was stopped" do
        reply
        write_with(own[:call], page("one"))
        build("Counter")
        request = reply
        write_with(own[:call], page("two"))
        allow(Monadic::Workbench::Revision).to receive(:copy_tree).and_return(false)
        expect(build("Counter")).to start_with("❌")
        WebSocketHelper::Replies.find(request).cancel!
        expect(build("Other")).to start_with("❌")
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('one')}\n"])
      end

      it "changes a script that does not say what runs it, and asks which file is meant when none can be told" do
        reply
        write_with(own[:call], "#!/bin/sh\necho one\n")
        build("Tool", kind: "cli")
        File.rename(file("tool.sh"), file("tool.py"))
        File.write(file("tool.py"), "print('old')\n")
        write_with(own[:call], edit("old", "new"))
        expect(JSON.parse(build("Tool", kind: nil))).to include("status" => "changed")
        expect(File.read(file("tool.py"))).to eq("print('new')\n")
        File.rename(file("tool.py"), file("tool.txt"))
        expect(build("Tool", kind: "cli")).to start_with("❌").and include("edit_file_in_shared_folder")
        expect(projects.length).to eq(1)
      end

      it "changes the one meant among projects of one name, and does not turn one kind into the other" do
        reply
        write_with(own[:call], page("one"))
        earlier = JSON.parse(build("Counter"))["folder"]
        allow(Time).to receive(:now).and_return(Time.now + 5)
        build("Counter", start_over: true)
        write_with(own[:call], page("two"))
        expect(JSON.parse(build(earlier))).to include("folder" => earlier)
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('two')}\n", "#{page('one')}\n"])
        expect(build("Counter", kind: "cli")).to start_with("❌")
      end

      it "finds the script it wrote again, whatever signs the name has and whatever other scripts are beside it" do
        { "Tool!" => "tool.sh", "C++" => "c.sh", "(My) tool" => "my_tool.sh", "🎮" => "app.sh" }.each do |name, script|
          reply
          write_with(own[:call], "#!/bin/sh\necho one\n")
          build(name, kind: "cli")
          project = projects.find { |path| File.exist?(File.join(path, script)) && !File.exist?(File.join(path, "aaa.sh")) }
          expect(project).not_to be_nil, name
          File.write(File.join(project, "aaa.sh"), "#!/bin/sh\necho other\n")
          write_with(own[:call], edit("echo one", "echo two"))
          expect(JSON.parse(build(name, kind: nil))).to include("status" => "changed"), name
          expect(File.read(File.join(project, script))).to include("echo two")
          expect(File.read(File.join(project, "aaa.sh"))).to include("echo other")
        end
      end

      it "adds no page to a command-line tool" do
        reply
        write_with(own[:call], "#!/bin/sh\necho one\n")
        build("Tool", kind: "cli")
        %w[index.html Index.HTML].each { |name| expect(app.add_project_file(name: "Tool", file_name: name)).to start_with("❌") }
        expect(Dir.children(projects.first)).to eq(["tool.sh"])
      end

      it "leaves no folder when the file cannot be saved" do
        reply
        write_with(own[:call], page("one"))
        allow(Monadic::Utils::SharedPathGuard).to receive(:write_file!).and_raise(Errno::ENOSPC)
        expect(build("Counter")).to start_with("❌").and include("Nothing was made")
        expect(projects).to eq([])
      end

      it "makes nothing where the folder of the projects is a link" do
        reply
        chat_folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "AutoForge")[:relative_dir]
        FileUtils.mkdir_p(File.join(@data, "elsewhere"))
        File.symlink(File.join(@data, "elsewhere"), File.join(@data, chat_folder, "auto_forge"))
        write_with(own[:call], page("one"))
        expect(build("Counter")).to start_with("❌")
        expect(Dir.children(File.join(@data, "elsewhere"))).to eq([])
      end

      it "puts back what a deleted turn changed, and takes away the project with the turn that made it" do
        first = reply
        write_with(own[:call], page("one"))
        build("Counter")
        made_it = message(first, "m1")

        second = reply
        write_with(own[:call], page("two"))
        build("Counter")
        changed_it = message(second, "m2")

        editor.trash_made_files(session, changed_it)
        expect(File.read(file)).to eq("#{page('one')}\n")
        editor.trash_made_files(session, made_it)
        expect(projects).to eq([])
      end
    end
  end
end
