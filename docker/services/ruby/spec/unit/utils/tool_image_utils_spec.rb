# frozen_string_literal: true

require 'spec_helper'
require 'base64'
require 'tmpdir'
require 'fileutils'
require_relative '../../../lib/monadic/utils/tool_image_utils'

# materialize_session_image bridges the gap between an uploaded image (stored in
# the session as a data URL) and the file-on-shared-volume that the video CLI
# generators require. Shared by the Veo and Grok image-to-video paths.
RSpec.describe Monadic::Utils::ToolImageUtils do
  let(:tmpdir) { Dir.mktmpdir }
  after { FileUtils.remove_entry(tmpdir) if File.directory?(tmpdir) }

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(tmpdir)
  end

  # 1x1 red PNG
  let(:png_b64) { 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' }
  let(:data_url) { "data:image/png;base64,#{png_b64}" }

  # The run folder an upload is written in.
  let(:job) do
    relative = 'conversations/c/artifacts/j_1'
    FileUtils.mkdir_p(File.join(tmpdir, relative))
    { path: File.join(tmpdir, relative), relative: relative }
  end

  def session_with_image(data:, type: nil, title: 'photo.png')
    img = { 'data' => data, 'title' => title }
    img['type'] = type if type
    { messages: [{ 'role' => 'user', 'text' => 'animate this', 'images' => [img] }] }
  end

  describe '.materialize_session_image' do
    it 'takes no upload, file name or image used last when the caller starts from an item only' do
      session = session_with_image(data: data_url)

      expect(described_class.materialize_session_image(session, image_path: 'cat.png', into: job, uploads: false)).to be_nil
      expect(Dir.glob(File.join(tmpdir, '**', '*')).select { |path| File.file?(path) }).to eq([])
    end

    it 'writes an uploaded data URL in the run folder and returns its path in the shared folder' do
      session = session_with_image(data: data_url)
      filename = described_class.materialize_session_image(session, into: job)

      expect(filename).to match(%r{\Aconversations/c/artifacts/j_1/video_gen_temp_\d+_[0-9a-f]+\.png\z})
      expect(Dir.children(tmpdir)).to eq(['conversations'])
      saved = File.join(tmpdir, filename)
      expect(File.exist?(saved)).to be true
      expect(File.binread(saved)).to eq(Base64.decode64(png_b64))
    end

    it 'derives the extension from a JPEG data URL' do
      session = session_with_image(data: "data:image/jpeg;base64,#{png_b64}")
      filename = described_class.materialize_session_image(session, into: job)
      expect(filename).to end_with('.jpg')
    end

    it 'ignores the literal "image_path" placeholder and still resolves the upload' do
      session = session_with_image(data: data_url)
      filename = described_class.materialize_session_image(session, image_path: 'image_path', into: job)
      # Upload takes precedence (image_path is only consulted when nil), and the
      # placeholder is never treated as a real filename.
      expect(File.basename(filename)).to match(/\Avideo_gen_temp_/)
    end

    it 'uses an explicit filename when no upload is present (and not the placeholder)' do
      expect(described_class.materialize_session_image({ messages: [] }, image_path: 'cat.jpg')).to eq('cat.jpg')
      expect(described_class.materialize_session_image({ messages: [] }, image_path: 'image_path')).to be_nil
    end

    it 'returns nil when there is nothing to resolve' do
      expect(described_class.materialize_session_image({ messages: [] })).to be_nil
    end

    it 'raises (does not silently downgrade) on an absurdly oversize upload' do
      huge = 'A' * (101 * 1024 * 1024)
      session = session_with_image(data: "data:image/png;base64,#{Base64.strict_encode64(huge)}")
      expect {
        described_class.materialize_session_image(session, into: job)
      }.to raise_error(Monadic::Utils::ToolImageUtils::ImageMaterializationError, /too large/)
    end

    it 'writes nothing without a run folder' do
      expect {
        described_class.materialize_session_image(session_with_image(data: data_url))
      }.to raise_error(Monadic::Utils::ToolImageUtils::ImageMaterializationError, /no chat folder/)
      expect(Dir.children(tmpdir)).to be_empty
    end

    it 'raises a materialization error when the shared dir is unavailable' do
      allow(Monadic::Utils::Environment).to receive(:data_path).and_return(nil)
      session = session_with_image(data: data_url)
      expect {
        described_class.materialize_session_image(session)
      }.to raise_error(Monadic::Utils::ToolImageUtils::ImageMaterializationError)
    end
  end

  # The name comes from a tool's output and the bytes go to a provider: only an
  # image directly in the shared folder is sent.
  describe '.encode_image_for_api' do
    let(:outside) { Dir.mktmpdir }
    after { FileUtils.remove_entry(outside) if File.directory?(outside) }

    before do
      File.write(File.join(outside, 'env'), "OPENAI_API_KEY=secret\n")
      File.binwrite(File.join(tmpdir, 'shot.png'), Base64.decode64(png_b64))
    end

    it 'sends an image, typed by its signature rather than its name' do
      FileUtils.cp(File.join(tmpdir, 'shot.png'), File.join(tmpdir, 'shot.jpg'))
      expect(described_class.encode_image_for_api('shot.png')[:media_type]).to eq('image/png')
      expect(described_class.encode_image_for_api('shot.jpg')[:media_type]).to eq('image/png')
    end

    it 'sends nothing without an image signature, whatever its name' do
      File.write(File.join(tmpdir, 'env.png'), "OPENAI_API_KEY=secret\n")
      expect(described_class.encode_image_for_api('env.png')).to be_nil
    end

    it 'sends nothing above or below the shared folder, nor through a link' do
      rel = File.join('..', File.basename(outside), 'env')
      expect(described_class.encode_image_for_api(rel)).to be_nil
      expect(described_class.encode_image_for_api(File.join(outside, 'env'))).to be_nil
      FileUtils.mkdir_p(File.join(tmpdir, 'sub'))
      FileUtils.cp(File.join(tmpdir, 'shot.png'), File.join(tmpdir, 'sub', 'a.png'))
      expect(described_class.encode_image_for_api('sub/a.png')).to be_nil
      File.symlink(File.join(tmpdir, 'shot.png'), File.join(tmpdir, 'linked.png'))
      expect(described_class.encode_image_for_api('linked.png')).to be_nil
    end
  end
end
