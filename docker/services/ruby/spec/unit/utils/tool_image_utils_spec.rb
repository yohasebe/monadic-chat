# frozen_string_literal: true

require 'spec_helper'
require 'base64'
require 'tmpdir'
require 'fileutils'
require_relative '../../../lib/monadic/utils/tool_image_utils'

# The image a video starts from, written where the generator scripts read it,
# and the images a tool's output names for the model.
RSpec.describe Monadic::Utils::ToolImageUtils do
  let(:tmpdir) { Dir.mktmpdir }
  after { FileUtils.remove_entry(tmpdir) if File.directory?(tmpdir) }

  before do
    allow(Monadic::Utils::Environment).to receive(:data_path).and_return(tmpdir)
  end

  # 1x1 red PNG
  let(:png_b64) { 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' }

  # The run folder an image is written in.
  let(:job) do
    relative = 'conversations/c/artifacts/j_1'
    FileUtils.mkdir_p(File.join(tmpdir, relative))
    { path: File.join(tmpdir, relative), relative: relative }
  end

  describe '.source_image' do
    it 'is the file named, or none, when no item is' do
      expect(described_class.source_image(into: job, image_path: 'cat.jpg', item: ' ')).to eq('cat.jpg')
      expect(described_class.source_image(into: job)).to be_nil
      expect(Dir.children(job[:path])).to be_empty
    end
  end

  describe '.write_image_bytes' do
    let(:bytes) { Base64.decode64(png_b64) }

    it 'writes the image in the run folder and returns its path in the shared folder' do
      filename = described_class.write_image_bytes(bytes, 'image/png', into: job)

      expect(filename).to match(%r{\Aconversations/c/artifacts/j_1/video_gen_temp_\d+_[0-9a-f]+\.png\z})
      expect(Dir.children(tmpdir)).to eq(['conversations'])
      expect(File.binread(File.join(tmpdir, filename))).to eq(bytes)
      expect(described_class.write_image_bytes(bytes, 'image/jpeg', into: job)).to end_with('.jpg')
    end

    it 'raises on an absurdly oversize image, and writes nothing without a run folder' do
      stub_const('Monadic::Utils::ToolImageUtils::MAX_IMAGE_DECODE_BYTES', 10)
      expect { described_class.write_image_bytes('A' * 11, 'image/png', into: job) }
        .to raise_error(described_class::ImageMaterializationError, /too large/)
      expect { described_class.write_image_bytes('A', 'image/png', into: nil) }
        .to raise_error(described_class::ImageMaterializationError, /no chat folder/)
      expect(Dir.children(job[:path])).to be_empty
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
