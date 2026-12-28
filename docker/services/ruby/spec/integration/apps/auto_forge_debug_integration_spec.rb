# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require_relative '../../../apps/auto_forge/auto_forge_page_check'

RSpec.describe 'AutoForge page check (integration)', type: :integration do
  let(:folder) { File.join(Monadic::Utils::Environment.data_path, "page_check_#{Process.pid}") }
  let(:check) do
    AutoForge::PageCheck.new { |command| MonadicApp.new.send_command(command: command, container: 'python', success: '', success_with_output: '', log: false) }
  end

  before { FileUtils.mkdir_p(folder) }
  after { FileUtils.rm_rf(folder) }

  def result_of(script)
    file = File.join(folder, 'index.html')
    File.write(file, "<!DOCTYPE html><html><head><title>Page</title></head><body><p>ready</p><script>#{script}</script></body></html>")
    check.call(file)
  rescue AutoForge::PageCheck::Unavailable => e
    skip(e.message)
  end

  it 'loads a page without errors' do
    expect(result_of("document.body.append('more')")).to include(loaded: true, javascript_errors: [])
  end

  it "gives a page's errors" do
    expect(result_of('missing_function()')[:javascript_errors].to_s).to include('missing_function')
  end

  it 'shows the page no other file, in a frame or by going to it' do
    File.write(File.join(folder, 'other.html'), "<title>Other</title><script>parent.found = true; console.error('OTHER FILE')</script>")
    other = "file:///monadic/data/#{File.basename(folder)}/other.html"
    framed = result_of("const f = document.createElement('iframe'); f.src = '#{other}'; document.body.append(f)")
    gone = result_of("location.href = '#{other}'")
    [framed, gone].each do |result|
      expect(result[:javascript_errors].to_s).to include('Not allowed to load local resource')
      expect(result[:javascript_errors].to_s).not_to include('OTHER FILE')
    end
  end

  it 'does not take keeping data in the browser for an error' do
    result = result_of("localStorage.setItem('a', '1'); if (localStorage.getItem('a') !== '1') throw new Error('lost')")
    expect(result[:javascript_errors]).to eq([])
  end

  it 'gives up a page whose script never ends' do
    result = result_of('while (true) {}')
    expect(result).to include(loaded: false)
    expect(result[:errors].to_s).to include('did not finish loading')
  end

  it 'opens a large page' do
    expect(result_of("const text = '#{'x' * 3_000_000}'; if (text.length !== 3000000) throw new Error('cut')")).to include(loaded: true, javascript_errors: [])
  end

  it 'lets the page reach nothing outside, and says what it asked for' do
    result = result_of("fetch('http://127.0.0.1:4444/status', { mode: 'no-cors' }).then(() => { throw new Error('reached') }, () => {})")
    expect(result[:requests_outside].to_s).to include('4444')
    expect(result[:javascript_errors]).to eq([])
  end
end
