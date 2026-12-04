# frozen_string_literal: true

# Intentionally independent of spec_helper: no developer configuration or API.
require 'rspec'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'json'
require 'time'
require_relative '../../../lib/monadic/utils/shared_path_guard'
require_relative '../../../lib/monadic/utils/shared_file_path'
require_relative '../../../lib/monadic/adapters/read_write_helper'
require_relative '../../../lib/monadic/shared_tools/file_operations'
require_relative '../../../lib/monadic/agents/audio_transcription_agent'
require_relative '../../../lib/monadic/agents/image_analysis_agent'
require_relative '../../../lib/monadic/mcp/conduit'
require_relative '../../../apps/drawio_grapher/drawio_grapher_tools'
require_relative '../../../lib/monadic/utils/selenium_helper'
require_relative '../../../apps/auto_forge/auto_forge_debugger'
require_relative '../../../lib/monadic/adapters/jupyter_helper'
require_relative '../../../lib/monadic/adapters/selenium_helper'
require_relative '../../support/generator_script_loader'
require_relative '../../../lib/monadic/workspace'

RSpec.describe 'Tool input boundaries' do
  let(:guard) { Monadic::Utils::SharedPathGuard }
  # The file tools work for a chat: each call here is one of this chat's.
  let(:chat_caller) { Struct.new(:chat_id, :session).new(Monadic::Workspace::Ids.generate(:chat), { parameters: { 'app_name' => 'Chat' } }) }
  let(:helper) do
    me = chat_caller
    Class.new do
      include MonadicSharedTools::FileOperations
      %i[write_file_to_shared_folder read_file_from_shared_folder list_files_in_shared_folder].each do |name|
        define_method(name) { |**args| super(**{ workbench: me }.merge(args)) }
      end
    end.new
  end
  let(:audio) { Class.new { include AudioTranscriptionAgent }.new }
  let(:vision) { Class.new { include ImageAnalysisAgent }.new }
  let(:drawio) do
    me = chat_caller
    Class.new do
      include DrawIOGrapher
      define_method(:write_drawio_file) { |**args| super(**{ workbench: me }.merge(args)) }
    end.new
  end
  let(:conduit) { Monadic::MCP::Conduit }

  around do |example|
    Dir.mktmpdir('tool-paths-') do |directory|
      @sandbox = File.realpath(directory)
      @root = File.join(@sandbox, 'shared')
      @outside = File.join(@sandbox, 'outside')
      FileUtils.mkdir_p([@root, @outside])
      example.run
    end
  end

  before do
    stub_const('CONFIG', {})
    stub_const('Monadic::VectorStore::BackendError', Class.new(StandardError))
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(@root)
    allow(Monadic::Utils::Environment).to receive(:shared_volume).and_return(@root)
    allow(Monadic::Utils::Environment).to receive(:state_path).and_return(File.join(@sandbox, 'state'))
    allow(Monadic::Utils::Environment).to receive(:in_container?).and_return(false)
    allow(conduit).to receive(:required_analysis_provider).and_return('openai')
    allow(Monadic::MCP::CostGuard).to receive(:reserve!)
      .and_return(instance_double(Monadic::MCP::CostGuard::Reservation, settle: nil, close: nil, charge: true, held: 0))
    allow(Monadic::MCP::CostGuard).to receive(:status).and_return({})
    allow(drawio).to receive(:sleep)
    allow(File).to receive(:read).and_call_original
    # Fail before any accidental real provider call.
    allow(HTTP).to receive(:headers) { raise 'Unexpected HTTP request' }
    allow(helper).to receive(:send_command) { raise 'Unexpected command' }
  end

  def fixture(name, root: @root, text: 'fixture')
    path = File.join(root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def outside_inputs(extension)
    outside = fixture("private#{extension}", root: @outside)
    File.symlink(@outside, File.join(@root, 'escape')) unless File.symlink?(File.join(@root, 'escape'))
    File.symlink(outside, File.join(@root, "linked#{extension}"))
    [outside, "../outside/private#{extension}", "escape/private#{extension}", "linked#{extension}",
     "escape/missing/deep/file#{extension}", "./../outside/private#{extension}"]
  end

  def shell_names(extension)
    ['$(printf INJECTED > sentinel)', '`printf INJECTED > sentinel`',
     'x"; printf INJECTED > sentinel; #', "x\"\nprintf INJECTED > sentinel\n#", "a'b", 'a;b'].map { |s| s + extension }
  end

  # The command is an argv (no shell reads it). Run it with printf in place
  # of the program: each argument arrives as it was given, and nothing in
  # one runs (the sentinel would show it).
  def shell_arguments(command, executable)
    expect(command).to be_an(Array)
    expect(command.first).to eq(executable)
    stdout, stderr, status = Open3.capture3('printf', '%s\\0', *command.drop(1), chdir: @root)
    expect(status.success?).to be(true), stderr
    expect(File.exist?(File.join(@root, 'sentinel'))).to be(false)
    stdout.split("\0")
  end

  def generator(name)
    path = File.expand_path("../../../scripts/generators/#{name}", __dir__)
    Object.new.tap { |script| script.instance_eval(File.read(path), path) }
  end

  describe 'shared path guard' do
    it 'rejects external files, traversal, links, dangling links and prefix siblings' do
      paths = outside_inputs('.txt')
      File.symlink(File.join(@outside, 'missing'), File.join(@root, 'dangling'))
      paths += ['dangling/new/file.txt', '/monadic/database/file.txt', "bad\0.txt", 'a/../file.txt']
      paths.each do |path|
        expect(guard.resolve_in_shared(path, must_exist: false)).to be_nil
        expect(helper.validate_file_path(path)).to be_nil
      end
    end

    it 'resolves missing descendants through the nearest real ancestor' do
      FileUtils.mkdir_p(File.join(@root, 'real'))
      File.symlink(File.join(@root, 'real'), File.join(@root, 'alias'))
      expect(helper.validate_file_path('alias/new/deep/file.txt')).to eq(File.join(@root, 'real/new/deep/file.txt'))
    end

    it 'supports a symlinked shared root without leaking host paths into container arguments' do
      alias_root = File.join(@sandbox, 'shared-alias')
      File.symlink(@root, alias_root)
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(alias_root)
      result = helper.write_file_to_shared_folder(filepath: 'sub/new.txt', content: 'text')
      expect(result[:success]).to be(true)
      expect(result[:saved_as]).to match(%r{\Aconversations/[^/]+/work/sub/new\.txt\z})
      expect(result[:execution_path]).to eq("/monadic/data/#{result[:saved_as]}")
      expect(guard.command_path(result[:saved_as], container: 'python')).to eq("/monadic/data/#{result[:saved_as]}")
    end

    it 'supports shared-relative and mount paths, Unicode, spaces and internal symlinks' do
      path = fixture('日本語 folder/file name.PNG')
      File.symlink(File.dirname(path), File.join(@root, 'alias'))
      ['日本語 folder/file name.PNG', path, '/monadic/data/日本語 folder/file name.PNG', 'alias/file name.PNG'].each do |name|
        expect(guard.resolve_in_shared(name, extensions: guard::IMAGE_EXTENSIONS)).to eq(path)
        expect(guard.command_path(name, container: 'python')).to eq('/monadic/data/日本語 folder/file name.PNG')
      end
      allow(Monadic::Utils::Environment).to receive(:in_container?).and_return(true)
      expect(guard.resolve_in_shared('/monadic/data/日本語 folder/file name.PNG')).to eq(path)
    end

    it 'agrees with download validation about symlinks, while allowing tool subfolders' do
      outside_inputs('.png')
      expect(Monadic::Utils::SharedFilePath.resolve('linked.png', @root)).to be_nil
      expect(guard.resolve_in_shared('linked.png')).to be_nil
      file = fixture('sub/picture.png')
      expect(guard.resolve_in_shared('sub/picture.png')).to eq(file)
      expect(Monadic::Utils::SharedFilePath.resolve('sub/picture.png', @root)).to be_nil
    end

    it 'checks both alias and real extensions and rejects non-files' do
      fixture('secret.txt')
      File.symlink(File.join(@root, 'secret.txt'), File.join(@root, 'alias.png'))
      FileUtils.mkdir_p(File.join(@root, 'directory.png'))
      %w[alias.png secret.txt directory.png].each do |name|
        expect(guard.resolve_in_shared(name, extensions: guard::IMAGE_EXTENSIONS)).to be_nil
      end
    end
  end

  describe 'document readers' do
    { fetch_text_from_file: ['file', 'content_fetcher.rb', '.txt', 'ruby'],
      fetch_text_from_pdf: ['pdf', 'pdf2txt.py', '.pdf', 'python'],
      fetch_text_from_office: ['file', 'office2txt.py', '.docx', 'python'] }.each do |method, (key, executable, extension, container)|
      it "#{method}: treats shell syntax as one literal filename" do
        (shell_names(extension) + ["日本語 folder/space name#{extension}", "-option#{extension}"]).each do |name|
          path = fixture(name)
          allow(helper).to receive(:send_command) do |command:, container:, **_, &block|
            args = shell_arguments(command, executable)
            expected = container == 'python' ? '/monadic/data/' + name : path
            expect(args.first).to eq(expected)
            block ? block.call('document text', '', double(success?: true)) : 'document text'
          end
          expect(helper.public_send(method, key.to_sym => name)).to eq('document text')
        end
      end

      it "#{method}: rejects external paths before executing a command" do
        outside_inputs(extension).each do |path|
          expect(helper.public_send(method, key.to_sym => path)).to start_with('Error:')
        end
        expect(helper).not_to have_received(:send_command)
      end
    end

    it 'reports failed stdout-only conversion and successful-exit office not-found as errors' do
      fixture('document.txt')
      fixture('document.docx')
      allow(helper).to receive(:send_command) do |**_, &block|
        block ? block.call('ERROR: binary file', '', double(success?: false)) : 'Error occurred: '
      end
      expect(helper.fetch_text_from_file(file: 'document.txt')).to match(/Error: .+/)
      allow(helper).to receive(:send_command) do |**_, &block|
        stdout = 'The specified file could not be found: file'
        block ? block.call(stdout, '', double(success?: true)) : stdout
      end
      expect(helper.fetch_text_from_office(file: 'document.docx')).to start_with('Error:')
    end

    it 'does not mistake ordinary text containing an error message for a command failure' do
      fixture('document.txt')
      allow(helper).to receive(:send_command) do |**_, &block|
        block ? block.call('ERROR: example documentation', '', double(success?: true)) : 'ERROR: example documentation'
      end
      expect(helper.fetch_text_from_file(file: 'document.txt')).to eq('ERROR: example documentation')
    end
  end

  describe 'shared writes and diagrams' do
    it 'does not create missing parents through an external symlink' do
      outside_inputs('.txt').each do |path|
        result = helper.write_file_to_shared_folder(filepath: path, content: 'overwrite')
        expect(!result[:success] || result[:saved_as].match?(%r{\Aconversations/[^/]+/work/})).to be(true), path
      end
      expect(File.read(File.join(@outside, 'private.txt'))).to eq('fixture')
      expect(File.exist?(File.join(@outside, 'missing'))).to be(false)
    end

    it 'writes nothing outside when a folder it made is swapped for a link before the write' do
      allow(Monadic::Utils::SharedPathGuard).to receive(:mkdir_p!).and_wrap_original do |original, path, **opts|
        original.call(path, **opts).tap do
          next unless File.basename(path) == 'new'

          FileUtils.rm_rf(path)
          File.symlink(@outside, path)
        end
      end
      result = helper.write_file_to_shared_folder(filepath: 'new/escape.txt', content: 'overwrite')
      expect(result[:success]).to be(false)
      expect(File.exist?(File.join(@outside, 'escape.txt'))).to be(false)
    end

    it 'writes nothing into the folders whose code the Ruby side loads or runs' do
      FileUtils.mkdir_p(File.join(@root, 'helpers'))
      File.symlink(File.join(@root, 'helpers'), File.join(@root, 'innocent'))
      ['helpers/x.rb', 'apps/x/x.mdsl', 'apps/x/helpers/y.rb', 'scripts/ruby', 'Helpers/x.rb', 'SCRIPTS/bash',
       './apps/x.rb', '/monadic/data/helpers/x.rb', 'innocent/x.rb', 'services/x/compose.yml',
       'Services/x/compose.yml'].each do |path|
        # Refused, or kept in the chat's work folder: never where the name points.
        result = helper.write_file_to_shared_folder(filepath: path, content: 'puts :ran')
        expect(!result[:success] || result[:saved_as].match?(%r{\Aconversations/[^/]+/work/})).to be(true), "#{path} was written"
      end
      written = Dir.glob(File.join(@root, '{apps,helpers,scripts,services,Helpers,SCRIPTS,Services}', '**', '*'), File::FNM_DOTMATCH)
                   .select { |f| File.file?(f) }
      expect(written).to be_empty
      expect(Dir.children(File.join(@root, 'helpers'))).to be_empty
    end

    it 'writes nothing where a loaded folder really is, when that folder is a link' do
      FileUtils.mkdir_p(File.join(@root, 'ordinary'))
      File.symlink(File.join(@root, 'ordinary'), File.join(@root, 'helpers'))
      %w[helpers/probe.rb ordinary/probe.rb].each do |path|
        result = helper.write_file_to_shared_folder(filepath: path, content: 'x')
        expect(!result[:success] || result[:saved_as].match?(%r{\Aconversations/[^/]+/work/})).to be(true), path
      end
      expect(Dir.children(File.join(@root, 'ordinary'))).to be_empty
    end

    it 'never writes through a link in the file\'s place' do
      FileUtils.mkdir_p(File.join(@root, 'notes'))
      target = fixture('notes/kept.txt', text: 'kept')
      File.symlink(target, File.join(@root, 'report.txt'))
      result = helper.write_file_to_shared_folder(filepath: 'report.txt', content: 'overwrite')
      expect(!result[:success] || result[:saved_as].match?(%r{\Aconversations/[^/]+/work/})).to be(true)
      expect(File.read(target)).to eq('kept')
    end

    it 'writes and appends valid Unicode subfolder names' do
      result = helper.write_file_to_shared_folder(filepath: '日本語 folder/new/file name.txt', content: 'first')
      expect(result[:success]).to be(true)
      expect(result[:saved_as]).to end_with('/work/日本語 folder/new/file name.txt')
      expect(helper.write_file_to_shared_folder(filepath: result[:filepath], content: 'second', mode: 'append')[:success]).to be(true)
      expect(File.read(File.join(@root, result[:saved_as]))).to eq('firstsecond')
    end

    it 'uses shell metacharacters literally in shared writes and diagrams' do
      shell_names('.txt').each do |name|
        result = helper.write_file_to_shared_folder(filepath: name, content: 'literal')
        # A name with a line break is refused; the others are kept as written.
        next expect(result[:success]).to(be(false)) if name.include?("\n")

        expect(result[:success]).to be(true)
        expect(File.read(File.join(@root, result[:saved_as]))).to eq('literal')
      end
      shell_names('.drawio').each do |name|
        said = drawio.write_drawio_file(content: '<mxCell id="2" value="A" vertex="1" parent="1"/>', filename: name)
        next expect(said).to(start_with('❌')) if name.include?("\n")

        expect(said).to include('saved successfully')
        saved = said[%r{as (conversations/[^/]+/work/.+)\.\z}m, 1]
        expect(File.file?(File.join(@root, saved))).to be(true)
      end
      expect(File.exist?(File.join(@root, 'sentinel'))).to be(false)
    end

    %i[write_drawio_file preview_drawio].each do |method|
      it "#{method}: refuses external paths and never starts a preview" do
        allow(drawio).to receive(:send_command) { raise 'Unexpected preview command' }
        outside_inputs('.drawio').each do |path|
          said = drawio.public_send(method, content: '<mxCell id="2" value="A" vertex="1" parent="1"/>', filename: path)
          # Refused, or kept in this chat's work folder: never where the path points.
          expect(said.start_with?('❌') || said.match?(%r{as conversations/[^/]+/work/})).to be(true), path
        end
        expect(File.read(File.join(@outside, 'private.drawio'))).to eq('fixture')
        expect(drawio).not_to have_received(:send_command)
      end
    end

    it 'writes legitimate diagrams and never returns backtraces on write failure' do
      FileUtils.mkdir_p(File.join(@root, '日本語 folder'))
      result = drawio.write_drawio_file(content: '<mxCell id="2" value="A" vertex="1" parent="1"/>', filename: '日本語 folder/space name')
      expect(result).to include('saved successfully')
      allow(Monadic::Utils::SharedPathGuard).to receive(:write_file!).and_raise(Errno::EACCES, 'private diagnostic')
      result = drawio.write_drawio_file(content: '<mxCell id="2" value="A" vertex="1" parent="1"/>', filename: 'denied')
      expect(result).to start_with('❌')
      expect(result).not_to match(/Backtrace|private diagnostic|\.rb:/)
    end
  end

  describe 'media and MCP inputs' do
    it 'rejects audio outside the shared folder or with a forbidden extension' do
      expect(Monadic::Utils::ProviderCapabilities).not_to receive(:resolve)
      (outside_inputs('.mp3') + [fixture('not_audio.txt')] + shell_names('.mp3')).each do |path|
        expect(audio.send(:resolve_audio_path, path)).to start_with('ERROR:')
        expect(audio.audio_transcription_agent(audio_path: path)).to start_with('ERROR:')
      end
    end

    it 'rejects images before reading any external bytes' do
      paths = outside_inputs('.png') + [fixture('not_image.txt')] + shell_names('.png')
      expect(File).not_to receive(:binread)
      paths.each { |path| expect(vision.send(:prepare_image_for_analysis, path)).to start_with('ERROR:') }
    end

    it 'resolves from the shared folder rather than CWD and accepts genuine media' do
      path = fixture('日本語 folder/sound name.MP3')
      expect(audio.send(:resolve_audio_path, '日本語 folder/sound name.MP3')).to eq(path)
      fixture('image name.png', text: 'image bytes')
      expect(vision.send(:prepare_image_for_analysis, './image name.png')[:base64]).to eq(Base64.strict_encode64('image bytes'))
      fixture('cwd.mp3', root: @outside)
      fixture('cwd.png', root: @outside)
      Dir.chdir(@outside) do
        expect(audio.send(:resolve_audio_path, 'cwd.mp3')).to start_with('ERROR:')
        expect(vision.send(:prepare_image_for_analysis, 'cwd.png')).to start_with('ERROR:')
      end
    end

    { handle_analyze_image: '.png', handle_transcribe_audio: '.mp3', handle_import_library: '.pdf' }.each do |method, extension|
      it "#{method}: rejects external files before invoking agents or import" do
        expect(conduit).not_to receive(:agent_host)
        expect(conduit).not_to receive(:extract_pdf_chunks)
        paths = outside_inputs(extension) + [fixture('wrong.txt')] + shell_names(extension)
        paths.each do |path|
          expect { conduit.public_send(method, 'path' => path, 'prompt' => 'describe', 'title' => 'test') }.to raise_error(ArgumentError)
        end
      end
    end

    it 'passes canonical valid media paths to MCP agents' do
      stub_const('CONFIG', CONFIG.merge('OPENAI_API_KEY' => 'test')) # checked before any budget is held
      image_path = fixture('日本語 folder/image name.png')
      audio_path = fixture('日本語 folder/audio name.mp3')
      host = double('agent')
      expect(host).to receive(:image_analysis_agent).with(message: 'describe', image_path: image_path).and_return('image')
      expect(host).to receive(:audio_transcription_agent).with(audio_path: audio_path, model: nil, response_format: 'text', lang_code: nil).and_return('audio')
      allow(conduit).to receive(:agent_host).and_return(host)
      expect(conduit.handle_analyze_image('path' => '日本語 folder/image name.png', 'prompt' => 'describe')[:success]).to be(true)
      expect(conduit.handle_transcribe_audio('path' => '日本語 folder/audio name.mp3')[:success]).to be(true)
    end

    it 'passes a canonical shared PDF to import and rejects CWD PDFs' do
      pdf = fixture('日本語 folder/file name.pdf')
      expect(Monadic::Library::Manager).to receive(:import_file)
        .with(hash_including(path: pdf, filename: 'file name.pdf', options: { title: 'test' }))
        .and_return({ conversation_id: 'c1', counts: {} })
      allow(conduit).to receive(:library_store).and_return(double('store'))
      expect(conduit.handle_import_library('path' => '日本語 folder/file name.pdf', 'title' => 'test')[:conversation_id]).to eq('c1')
      fixture('cwd.pdf', root: @outside)
      Dir.chdir(@outside) do
        expect { conduit.handle_import_library('path' => 'cwd.pdf', 'title' => 'test') }.to raise_error(ArgumentError)
      end
    end
  end

  describe 'generator local inputs' do
    %w[image_generator_openai.rb video_generator_gemini.rb].each do |script_name|
      it "#{script_name}: rejects external images through the actual CLI" do
        path = fixture('private.png', root: @outside)
        expect(File).not_to receive(:read).with('/monadic/config/env')
        expect(File).not_to receive(:read).with(File.join(Dir.home, 'monadic/config/env'))
        expect(File).not_to receive(:binread).with(path)
        args = ['-p', 'test', '-i', path]
        args += ['-o', 'edit'] if script_name == 'image_generator_openai.rb'
        allow(STDERR).to receive(:puts)
        _script, output = GeneratorScriptLoader.run_cli(script_name, args)
        expect(output).to include('Invalid shared image path', 'false')
        # Stopped before any request: the server keeps no image as sent.
        expect(output).not_to include('posted')
      end
    end

    it 'rejects OpenAI image paths before credentials or HTTP are touched' do
      script = generator('image_generator_openai.rb')
      allow(script).to receive(:image_request_problem).and_return(nil)
      expect(script).not_to receive(:get_api_key)
      paths = outside_inputs('.png') + [fixture('wrong.txt')] + shell_names('.png')
      paths.each do |path|
        expect(script.generate_image(operation: 'edit', images: [path])[:success]).to be(false)
      end
    end

    it 'accepts shared image files and normalizes them before credentials' do
      script = generator('image_generator_openai.rb')
      allow(script).to receive(:image_request_problem).and_return(nil)
      png = "\x89PNG\r\n\x1A\n".b + ("x" * 16)
      fixture('日本語 folder/image name.png', text: png)
      expect(script).to receive(:get_api_key) { throw :validated }
      result = catch(:validated) do
        script.generate_image(operation: 'edit', images: ['日本語 folder/image name.png'])
        :rejected
      end
      expect(result).to be_nil
    end

    it 'reads the images to edit once: a try again sends the same bytes' do
      script = generator('image_generator_openai.rb')
      allow(script).to receive(:image_request_problem).and_return(nil)
      allow(script).to receive(:get_api_key).and_return('test-key')
      allow(script).to receive(:sleep)
      path = fixture('edit.png', text: "\x89PNG\r\n\x1A\n".b + 'first')
      sent = []
      client = Object.new
      client.define_singleton_method(:headers) { |*| client }
      client.define_singleton_method(:post) do |_url, form:|
        sent << Array(form[:'image[]']).map(&:to_s)
        # The file changes between the tries.
        File.binwrite(path, "\x89PNG\r\n\x1A\n".b + "changed #{sent.size}")
        status = Object.new
        status.define_singleton_method(:success?) { false }
        status.define_singleton_method(:to_i) { 503 }
        Struct.new(:status, :body).new(status, '{"error":{"message":"busy"}}')
      end
      allow(Monadic::Utils::HttpClient).to receive(:generation).and_return(client)
      result = script.generate_image(operation: 'edit', model: 'gpt-image-2', prompt: 'x', images: ['edit.png'])
      expect(result[:success]).to be(false)
      expect(sent.size).to be > 1
      expect(sent.uniq.size).to eq(1)
    end

    it 'reads an input only from the input folder of its own run' do
      job_output = Monadic::Workbench::JobOutput
      Dir.mktmpdir do |state|
        store = Monadic::Workbench::Store.new(File.join(state, 'workbench'))
        chat = Monadic::Workspace::Ids.generate(:chat)
        mine = job_output.make(chat, store: store)
        other = job_output.make(chat, store: store)
        path = job_output.put_input!(other, 'input.png', 'bytes', root: store.root)
        expect(job_output.read_input(path, root: store.root, job: other)).to eq('bytes')
        expect { job_output.read_input(path, root: store.root, job: mine) }.to raise_error(job_output::Refused)
        # The script takes inputs only from the run it writes for.
        allow(Monadic::Workbench::Store).to receive(:default).and_return(store)
        script = generator('image_generator_openai.rb')
        result = script.read_inputs(operation: 'edit', out_dir: job_output.out_dir(mine), job_inputs: [path])
        expect(result).to include(success: false)
        expect(result[:message]).to include('another run')
      end
    end

    it 'rejects video generator external images and forbidden extensions without reading bytes' do
      script = generator('video_generator_gemini.rb')
      paths = outside_inputs('.png') + [fixture('wrong.txt')] + shell_names('.png')
      expect(File).not_to receive(:binread)
      expect(script).not_to receive(:get_api_key)
      paths.each do |path|
        expect(script.resolve_image_path(path)).to be_nil
        expect(script.encode_image_to_data_url(path)).to be_nil
        expect(script.generate_video('test', path)[:success]).to be(false)
      end
    end

    it 'encodes a shared Unicode image and does not resolve CWD images' do
      script = generator('video_generator_gemini.rb')
      path = fixture('日本語 folder/image name.png', text: "\x89PNG".b + 'x' * 1024)
      expect(script.resolve_image_path('日本語 folder/image name.png')).to eq(path)
      expect(script.encode_image_to_data_url('日本語 folder/image name.png')).to start_with('data:image/png;base64,')
      fixture('cwd.png', root: @outside)
      Dir.chdir(@outside) { expect(script.resolve_image_path('cwd.png')).to be_nil }
    end
  end

  describe 'Python command callers' do
    # Only the caller's own command is checked, not the slot count before it.
    before do
      MonadicSharedTools::BrowserOwner.reset!
      allow(MonadicSharedTools::BrowserOwner).to receive(:observe).and_return({ sessions: [], max: 3 })
    end

    %i[run_jupyter_cells clear_jupyter_outputs].each do |method|
      it "#{method}: passes notebook names as literal arguments" do
        (shell_names('.ipynb') + ['日本語 folder/space name.ipynb']).each do |name|
          fixture(name)
          allow(helper).to receive(:send_command) do |command:, **_|
            args = shell_arguments(command, 'jupyter')
            expect(args).to include('/monadic/data/' + name)
            true
          end
          expect(helper.public_send(method, filename: name)).not_to start_with('Error:')
        end
      end

      it "#{method}: rejects external notebooks before invoking Python" do
        outside_inputs('.ipynb').each do |path|
          expect(helper.public_send(method, filename: path)).to start_with('Error:')
        end
        expect(helper).not_to have_received(:send_command)
      end
    end

    it 'passes Selenium URLs as one argument with no shell, or refuses them' do
      allow(MonadicSharedTools::BrowserOwner).to receive(:with_job).and_yield
      expect(helper).not_to receive(:send_command)
      expect(Open3).not_to receive(:capture3).with('bash', any_args)
      seen = []
      allow(Monadic::Shell).to receive(:exec) do |container:, argv:, **_|
        expect(container).to eq(:python)
        seen << argv
        ['page', %(MONADIC_RESPONSES {"responses": [{"url": "https://example.com/", "address": "93.184.216.34"}]}),
         instance_double(Process::Status, success?: true)]
      end
      (shell_names('') + ['a|b', 'a`b`', "a\nb", '$(id)']).each do |payload|
        url = 'https://example.com/' + payload
        result = helper.selenium_fetch(url: url)
        if result == 'page'
          expect(seen.last[seen.last.index('--url') + 1]).to eq(url)
        else
          expect(result).to start_with('Error occurred:')
        end
      end
      expect(seen).not_to be_empty
    end

    it 'passes debugger arguments one each on the send_command route' do
      debugger = AutoForge::Debugger.new
      (shell_names('.html') + ['日本語 folder/space name.html']).each do |name|
        path = fixture(name)
        allow(debugger).to receive(:send_command) do |command:, **_|
          expect(shell_arguments(command, 'debug_html.py')).to eq(['--json', '/monadic/data/' + name])
          '{"success":true}'
        end
        expect(debugger.send(:execute_debug_script, path)['success']).to be(true)
      end
    end

    it 'uses argv without a shell on the debugger standalone route' do
      debugger = AutoForge::Debugger.new
      # Another spec adds send_command to SeleniumHelper at file load time.
      # A standalone debugger has no such method; isolate that shape locally.
      debugger.singleton_class.undef_method(:send_command) if debugger.respond_to?(:send_command)
      expect(debugger).not_to receive(:`)
      name = shell_names('.html').first
      path = fixture(name)
      expect(Open3).to receive(:capture2e).with(
        'docker', 'exec', '-w', '/monadic/data', 'monadic-chat-python-container',
        'python', '/monadic/scripts/utilities/debug_html.py', '--json', '/monadic/data/' + name
      ).and_return(['{"success":true}', double(success?: true)])
      expect(debugger.send(:execute_debug_script, path)['success']).to be(true)
    end

    it 'rejects debugger external inputs without copying or starting a container' do
      debugger = AutoForge::Debugger.new
      expect(debugger).not_to receive(:check_selenium_or_error)
      expect(debugger).not_to receive(:send_command)
      expect(Open3).not_to receive(:capture2e)
      expect(FileUtils).not_to receive(:cp)
      outside_inputs('.html').each do |path|
        expect(debugger.send(:execute_debug_script, path)['success']).to be(false)
        expect(debugger.debug_html(path)[:success]).to be(false)
      end
    end
  end
end
