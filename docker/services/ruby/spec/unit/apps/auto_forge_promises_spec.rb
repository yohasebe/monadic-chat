# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../../support/mdsl_source"
require_relative "../../../apps/auto_forge/auto_forge_tools"
require_relative "../../../lib/monadic/utils/websocket/message_editor"

# What AutoForge promises for each provider, through the tools the model
# calls.
RSpec.describe "AutoForge, from the tool to the file" do
  apps = { "openai" => "AutoForgeOpenAI", "claude" => "AutoForgeClaude", "grok" => "AutoForgeGrok",
           "gemini" => "AutoForgeGemini", "deepseek" => "AutoForgeDeepSeek", "meta" => "AutoForgeMeta", "mistral" => "AutoForgeMistral",
           "ollama" => "AutoForgeOllama" }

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

  apps.each do |provider, app_name|
    describe provider do
      let(:app) do
        MdslSource.load(File.expand_path("../../../apps/auto_forge/auto_forge_#{provider}.mdsl", __dir__))
        Object.const_get(app_name).new
      end
      let(:script) { "#!/bin/sh\necho one\n" }

      def build(name, content, kind: "web", **more)
        app.generate_application(name: name, content: content, kind: kind, **more)
      end

      # The chat, as the shared file tools are told of it.
      def here
        request = Monadic::Workspace::RequestContext.current.request_id
        Monadic::Workbench::Caller.new(chat_id: chat, epoch: 1, request_id: request, session: session)
      end

      def file(name = "index.html", project: projects.first)
        File.join(project, name)
      end

      it "asks no model for the code" do
        reply
        expect(app).not_to receive(:api_request)
        expect(app).not_to receive(:send_query)
        build("Counter", page("one"))
        expect(app.methods.grep(/\Acall_\w+_code\z/)).to eq([])
      end

      it "saves a web application as one file of the chat, as it was given" do
        reply
        given = page("<pre>\n- first\n+ second\n---\n```\ncode\n```\n</pre>", css: ":root {\n--accent: null;\n}")
        told = JSON.parse(build("Counter", given))
        expect(told).to include("status" => "made", "project" => "Counter")
        expect(File.join(@data, told["file"])).to eq(file)
        expect(told["next"]).to include("not been opened", "debug_application")
        expect(Dir.children(projects.first)).to eq(["index.html"])
        expect(File.read(file)).to eq("#{given}\n")
      end

      it "tells the kind of a new application from its content when it is not given" do
        reply
        expect(JSON.parse(build("Counter", page("one"), kind: nil))["file"]).to end_with("/index.html")
        expect(JSON.parse(build("Fenced", "```html\n#{page('one')}\n```", kind: ""))["file"]).to end_with("/index.html")
        expect(JSON.parse(build("Tool", script, kind: nil))["file"]).to end_with(".sh")
        expect(build("Cut", page("one").delete_suffix("</html>"), kind: nil)).to start_with("❌").and include("not a whole HTML page")
        expect(build("Tag", page("one").sub("html>", "htmlx>"), kind: nil)).to start_with("❌").and include("kind is one of: web, cli")
        expect(build("Neither", "print('one')", kind: nil)).to start_with("❌").and include("kind is one of: web, cli")
        expect(projects.length).to eq(3)
      end

      it "writes the application of the same name anew, in its place" do
        reply
        build("Counter", page("one"))
        expect(JSON.parse(build("counter", page("two"), kind: nil))).to include("status" => "changed")
        expect(projects.length).to eq(1)
        expect(File.read(file)).to eq("#{page('two')}\n")
      end

      it "makes another project of the same name when a fresh start is asked for" do
        reply
        build("Counter", page("one"))
        allow(Time).to receive(:now).and_return(Time.now + 5)
        build("Counter", page("fresh"), start_over: true)
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('one')}\n", "#{page('fresh')}\n"])
      end

      it "takes the later project for the newer when the local clock went back between the two" do
        zone = ENV["TZ"]
        ENV["TZ"] = "America/New_York"
        reply
        allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 1, 5, 55).localtime)
        build("Counter", page("one"))
        allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 1, 6, 5).localtime)
        build("Counter", page("fresh"), start_over: true)
        build("Counter", page("changed"), kind: nil)
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('one')}\n", "#{page('changed')}\n"])
      ensure
        ENV["TZ"] = zone
      end

      it "leaves the application as it was when what it is given is no whole page, or the same" do
        reply
        build("Counter", page("one"))
        [nil, " ", "a counter", [page("two")], page("two").delete_suffix("</html>"), "<body>two</body>", page("one"),
         "<!DOCTYPE html><html><body><script>const end = \"</html>\";", "Here it is:\n#{page('two')}"].each do |content|
          expect(build("Counter", content)).to start_with("❌"), content.inspect
          expect(File.read(file)).to eq("#{page('one')}\n")
        end
      end

      it "makes no project of what is not whole, or of a kind there is not" do
        reply
        expect(build("Counter", "<!DOCTYPE html>\n<html><body>cut")).to start_with("❌").and include("Nothing was made")
        ["print('one')", "#!", "#!/bin/sh", "#!/bin/sh\n\n", "Here:\n#{script}"].each do |content|
          expect(build("Counter", content, kind: "cli")).to start_with("❌").and(include("first line")), content
        end
        expect(build("Counter", page("one"), kind: "other")).to include("kind")
        expect(projects).to eq([])
      end

      it "saves a command-line tool that can be run, writes it anew in place, and adds a file to it" do
        reply
        build("Line Counter", "#!/usr/bin/env python3\nprint('one')", kind: "cli")
        path = file("line_counter.py")
        expect(File.executable?(path)).to be(true)

        build("Line Counter", "#!/usr/bin/env python3\nprint('two')\n", kind: nil)
        expect(File.read(path)).to eq("#!/usr/bin/env python3\nprint('two')\n")
        expect(File.executable?(path)).to be(true)

        readme = "```sh\n./line_counter.py\n```"
        told = JSON.parse(app.add_project_file(name: "Line Counter", file_name: "README.md", content: readme))
        expect(told).to include("status" => "added")
        expect(File.read(file("README.md"))).to eq("#{readme}\n")
        expect(JSON.parse(app.list_projects)).to contain_exactly(include("name" => "Line Counter", "kind" => "cli",
                                                                          "files" => ["README.md", "line_counter.py"]))
        folder = JSON.parse(app.list_projects).first["folder"]
        expect(JSON.parse(build(folder, "#!/usr/bin/env python3\nprint('three')", kind: "cli"))).to include("status" => "changed")
        expect(projects.length).to eq(1)
      end

      it "adds no file without content, and none that would be taken for the page or the script" do
        reply
        build("Tool", script, kind: "cli")
        [" ", nil, ["x"]].each { |content| expect(app.add_project_file(name: "Tool", file_name: "README.md", content: content)).to start_with("❌") }
        %w[index.html Index.HTML tool.sh Tool.py ../x.md].each do |name|
          expect(app.add_project_file(name: "Tool", file_name: name, content: "x")).to start_with("❌"), name
        end
        expect(Dir.children(projects.first)).to eq(["tool.sh"])
      end

      it "does not write over what the user changed since it was read or written, until it is read again" do
        reply
        path = JSON.parse(build("Counter", page("one")))["file"]
        build("Counter", page("two"))
        File.write(file, page("mine"))
        expect(build("Counter", page("three"))).to start_with("❌").and include("read_file_from_shared_folder", path)
        edited = app.edit_file_in_shared_folder(filepath: path, old_text: "mine", new_text: "mine, edited", workbench: here)
        expect(edited).to include(success: true)
        expect(build("Counter", page("three"))).to start_with("❌")
        expect(File.read(file)).to eq(page("mine, edited"))

        app.read_file_from_shared_folder(filepath: path, workbench: here)
        expect(JSON.parse(build("Counter", page("three")))).to include("status" => "changed")
        app.edit_file_in_shared_folder(filepath: path, old_text: "three", new_text: "four", workbench: here)
        expect(JSON.parse(build("Counter", page("five")))).to include("status" => "changed")
      end

      it "does not write over a file beside the script that it has not read" do
        reply
        build("Tool", script, kind: "cli")
        File.write(file("README.md"), "A note of the user's.")
        add = -> { app.add_project_file(name: "Tool", file_name: "README.md", content: "new") }
        expect(add.call).to start_with("❌")
        expect(File.read(file("README.md"))).to eq("A note of the user's.")
        app.read_file_from_shared_folder(filepath: File.join(projects.first.delete_prefix("#{@data}/"), "README.md"), workbench: here)
        expect(JSON.parse(add.call)).to include("status" => "added")
      end

      it "does not write over what the user saved while the project was being kept" do
        reply
        build("Tool", script, kind: "cli")
        reply
        users = { "tool.sh" => "#!/bin/sh\necho mine\n", "README.md" => "A note of the user's." }
        allow(Monadic::Workbench::Revision).to receive(:changing).and_wrap_original do |changing, *args, **more, &write|
          changing.call(*args, **more) do
            users.each { |name, text| File.write(file(name), text) }
            write.call
          end
        end
        expect(build("Tool", script.sub("one", "two"), kind: nil)).to start_with("❌").and include("not as you last read it")
        expect(File.read(file("tool.sh"))).to eq(users["tool.sh"])
        File.write(file("tool.sh"), script)
        app.read_file_from_shared_folder(filepath: file("tool.sh").delete_prefix("#{@data}/"), workbench: here)
        allow(Monadic::Workbench::Revision).to receive(:changing).and_wrap_original do |changing, *args, **more, &write|
          changing.call(*args, **more) do
            File.rename(file("tool.sh"), file("mine.sh"))
            write.call
          end
        end
        expect(build("Tool", script.sub("one", "two"), kind: nil)).to start_with("❌").and include("not as you last read it")
        expect(File.exist?(file("tool.sh"))).to be(false)
        expect(File.read(file("mine.sh"))).to eq(script)
        allow(Monadic::Workbench::Revision).to receive(:changing).and_call_original
        File.rename(file("mine.sh"), file("tool.sh"))
        allow(Monadic::Utils::CodeReply).to receive(:bare).and_wrap_original do |bare, text|
          File.rename(file("tool.sh"), file("mine.sh"))
          bare.call(text)
        end
        expect(build("Tool", script.sub("one", "two"), kind: nil)).to start_with("❌").and include("not as you last read it")
        expect(File.exist?(file("tool.sh"))).to be(false)
        allow(Monadic::Utils::CodeReply).to receive(:bare).and_call_original
        File.rename(file("mine.sh"), file("tool.sh"))
        File.delete(file("README.md"))
        allow(Monadic::Utils::SharedPathGuard).to receive(:write_file!).and_wrap_original do |write, path, *args, **more|
          File.write(path, "A note of the user's.")
          write.call(path, *args, **more)
        end
        expect(app.add_project_file(name: "Tool", file_name: "README.md", content: "new")).to start_with("❌").and include("not as you last read it")
        expect([file("tool.sh"), file("README.md")].map { |path| File.read(path) }).to eq([script, "A note of the user's."])
      end

      it "changes nothing it cannot keep, and makes nothing for a reply that was stopped" do
        reply
        build("Counter", page("one"))
        request = reply
        allow(Monadic::Workbench::Revision).to receive(:copy_tree).and_return(false)
        expect(build("Counter", page("two"))).to start_with("❌")
        WebSocketHelper::Replies.find(request).cancel!
        expect(build("Other", page("two"))).to start_with("❌")
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('one')}\n"])
      end

      it "asks which file is meant when none can be told for the script" do
        reply
        build("Tool", script, kind: "cli")
        File.write(file("tool.sh"), "echo one\n")
        File.rename(file("tool.sh"), file("tool.txt"))
        expect(build("Tool", script, kind: "cli")).to start_with("❌").and include("edit_file_in_shared_folder")
        expect(projects.length).to eq(1)
      end

      it "changes the one meant among projects of one name, and does not turn one kind into the other" do
        reply
        earlier = JSON.parse(build("Counter", page("one")))["folder"]
        allow(Time).to receive(:now).and_return(Time.now + 5)
        build("Counter", page("one"), start_over: true)
        expect(JSON.parse(build(earlier, page("two")))).to include("folder" => earlier)
        expect(projects.map { |path| File.read(file(project: path)) }).to eq(["#{page('two')}\n", "#{page('one')}\n"])
        expect(build("Counter", script, kind: "cli")).to start_with("❌")
      end

      it "finds the script it wrote again, whatever signs the name has and whatever other scripts are beside it" do
        { "Tool!" => "tool.sh", "C++" => "c.sh", "(My) tool" => "my_tool.sh", "🎮" => "app.sh" }.each do |name, own|
          reply
          build(name, script, kind: "cli")
          project = projects.find { |path| File.exist?(File.join(path, own)) && !File.exist?(File.join(path, "aaa.sh")) }
          expect(project).not_to be_nil, name
          File.write(File.join(project, "aaa.sh"), "#!/bin/sh\necho other\n")
          expect(JSON.parse(build(name, script.sub("one", "two"), kind: nil))).to include("status" => "changed"), name
          expect(File.read(File.join(project, own))).to include("echo two")
          expect(File.read(File.join(project, "aaa.sh"))).to include("echo other")
        end
      end

      it "leaves no folder when the file cannot be saved" do
        reply
        allow(Monadic::Utils::SharedPathGuard).to receive(:write_file!).and_raise(Errno::ENOSPC)
        expect(build("Counter", page("one"))).to start_with("❌").and include("Nothing was made")
        expect(projects).to eq([])
      end

      it "makes nothing where the folder of the projects is a link" do
        reply
        chat_folder = Monadic::Workspace::Folders.ensure_for_chat!(chat, app_name: "AutoForge")[:relative_dir]
        FileUtils.mkdir_p(File.join(@data, "elsewhere"))
        File.symlink(File.join(@data, "elsewhere"), File.join(@data, chat_folder, "auto_forge"))
        expect(build("Counter", page("one"))).to start_with("❌")
        expect(Dir.children(File.join(@data, "elsewhere"))).to eq([])
      end

      it "puts back what a deleted turn changed, and takes away the project with the turn that made it" do
        first = reply
        build("Counter", page("one"))
        made_it = message(first, "m1")

        second = reply
        build("Counter", page("two"))
        changed_it = message(second, "m2")

        editor.trash_made_files(session, changed_it)
        expect(File.read(file)).to eq("#{page('one')}\n")
        editor.trash_made_files(session, made_it)
        expect(projects).to eq([])
      end
    end
  end
end
