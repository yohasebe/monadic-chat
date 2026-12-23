# frozen_string_literal: true

require 'spec_helper'
require 'monadic/utils/live_responses'

RSpec.describe Monadic::LiveResponses do
  let(:logs) { [] }
  let(:asked) { [] }
  let(:answers) { {} }

  before do
    allow(Monadic::Utils::ExtraLogger).to receive(:log) { |&block| logs << block.call }
    client = double('client')
    allow(HTTP).to receive(:auth).with('Bearer sk-test-Dunmoor').and_return(client)
    allow(client).to receive(:timeout).with(described_class::REQUEST).and_return(client)
    allow(client).to receive(:delete) do |url|
      asked << url
      answer = answers.fetch(url.split('/').last, [200])
      answer = answer.size > 1 ? answer.shift : answer.first
      raise answer if answer.is_a?(Class)

      double('response', status: answer)
    end
  end

  def forget(responses, again: [0, 0])
    responses = responses.to_h { |id| [id, true] } if responses.is_a?(Array)
    described_class.forget(responses, api_key: 'sk-test-Dunmoor', tag: 'tab', again: again)&.join
  end

  def names = asked.map { |url| url.split('/').last }

  it 'deletes each response once, and logs how many' do
    forget({ 'resp_a' => true, 'resp_b' => false })
    expect(asked).to eq(%w[https://api.openai.com/v1/responses/resp_a https://api.openai.com/v1/responses/resp_b])
    expect(logs).to eq(['[Live session=tab] backend responses deleted=2 not deleted=0 not known=0'])
  end

  it 'takes one that ended and is not there as gone, and tries what failed twice more' do
    answers.merge!('resp_a' => [404], 'resp_b' => [409, 200], 'resp_c' => [HTTP::TimeoutError, 500, 200], 'resp_d' => [500])
    forget(%w[resp_a resp_b resp_c resp_d])
    expect(names).to eq(%w[resp_a resp_b resp_c resp_d resp_b resp_c resp_d resp_c resp_d])
    expect(logs).to eq(['[Live session=tab] backend responses deleted=3 not deleted=1 not known=0'])
  end

  it 'does not take an answer that sends it elsewhere as deleted' do
    answers['resp_a'] = [302]
    forget(%w[resp_a])
    expect(names).to eq(%w[resp_a] * 3)
    expect(logs).to eq(['[Live session=tab] backend responses deleted=0 not deleted=1 not known=0'])
  end

  it 'asks again for one that was not seen to end and is not there, and does not count it as deleted' do
    answers.merge!('resp_a' => [404, 404, 200], 'resp_b' => [404])
    forget({ 'resp_a' => false, 'resp_b' => false })
    expect(names).to eq(%w[resp_a resp_b] * 3)
    expect(logs).to eq(['[Live session=tab] backend responses deleted=1 not deleted=0 not known=1'])
  end

  it 'waits before each further try, the second time long enough for a response to be done' do
    allow(described_class).to receive(:sleep)
    answers['resp_a'] = [404]
    described_class.forget({ 'resp_a' => false }, api_key: 'sk-test-Dunmoor').join
    expect(described_class).to have_received(:sleep).with(5).ordered
    expect(described_class).to have_received(:sleep).with(60).ordered
  end

  it 'waits for nothing once all are gone' do
    allow(described_class).to receive(:sleep)
    described_class.forget({ 'resp_a' => false }, api_key: 'sk-test-Dunmoor').join
    expect(described_class).not_to have_received(:sleep).with(5)
  end

  it 'asks for nothing that is no part of an address, and counts it as not deleted' do
    forget(['../files', 'a/b', '..', 'resp_a?x=1', "resp_a\nb"])
    expect(asked).to eq([])
    expect(logs).to eq(['[Live session=tab] backend responses deleted=0 not deleted=5 not known=0'])
  end

  it 'asks for no more once the time for all is over' do
    stub_const('Monadic::LiveResponses::ALL', 0)
    forget(%w[resp_a])
    expect(asked).to eq([])
    expect(logs.last).to end_with('deleted=0 not deleted=1 not known=0')
  end

  it 'begins nothing with no response or no key' do
    expect(described_class.forget({}, api_key: 'sk-test-Dunmoor')).to be_nil
    expect(described_class.forget({ 'resp_a' => true }, api_key: nil)).to be_nil
    expect(asked).to eq([])
  end
end
