# frozen_string_literal: true

require 'spec_helper'
require_relative '../../support/mdsl_source'

# Guards the relay-fidelity guardrails added after the Music Analyst incident:
# orchestrator LLMs were found embellishing or reinterpreting authoritative
# tool/subagent results (measured audio features, web sources)
# when synthesizing the final answer. Each app below
# now carries an explicit faithful-relay section in its system prompt; these
# examples pin the load-bearing phrases across ALL provider variants so a
# future prompt edit can't silently drop the guardrail in one variant.
RSpec.describe 'Relay-fidelity prompt guardrails' do
  apps_root = File.expand_path('../../../apps', __dir__)

  def self.variants(apps_root, dir, glob)
    Dir.glob(File.join(apps_root, dir, glob)).sort
  end

  describe 'Music Tutor (all variants)' do
    variants(apps_root, 'music_lab', 'music_lab_*.mdsl').each do |path|
      context File.basename(path) do
        let(:content) { MdslSource.system_prompt(path) }

        it 'presents measured results exactly as the tool returned them' do
          expect(content).to match(/measured values first, exactly as they were returned/i)
          expect(content).to match(/Do not round or correct them/i)
        end

        it 'keeps theory commentary separate from measurements' do
          expect(content).to match(/in a section of its own, comment on the harmony/i)
          expect(content).to match(/not surer than they are/i)
        end
      end
    end
  end

  describe 'Music Analyst' do
    let(:content) { MdslSource.system_prompt(File.join(apps_root, 'music_analyst', 'music_analyst_gemini.mdsl')) }

    it 'relays the critique without adding to it, as what the critique heard' do
      expect(content).to match(/Relay the critique faithfully/i)
      expect(content).to match(/add no interpretation of your own/i)
      expect(content).to match(/never give them as measured facts/i)
    end

    it 'keeps the measured section to the measured values' do
      expect(content).to match(/use only the values `measure_music` returned/i)
    end

    it 'asks for the critique again for a new question about the sound' do
      expect(content).to match(/You cannot hear the recording yourself/i)
      expect(content).to match(/use `critique_music` again/i)
    end
  end

  describe 'Research Assistant (all variants)' do
    variants(apps_root, 'research_assistant', 'research_assistant_*.mdsl').each do |path|
      context File.basename(path) do
        let(:content) { MdslSource.system_prompt(path) }

        it 'pins the Source Fidelity section' do
          expect(content).to match(/## Source Fidelity/i)
          expect(content).to match(/Do NOT upgrade a source's speculation into fact/i)
          expect(content).to match(/quoted must be quoted exactly/i)
        end
      end
    end
  end
end
