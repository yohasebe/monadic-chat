# frozen_string_literal: true

require 'spec_helper'

# Which apps come with Monadic Chat, as they are loaded and registered.
RSpec.describe MonadicDSL::BuiltInApps do
  def define(name, base: nil)
    MonadicDSL.app(name) do
      based_on base if base
      description 'x'
      system_prompt 'x'
      llm { provider 'openai' }
    end
  end

  # Whether each app counts as one of Monadic Chat once all are registered
  # (app name => class, where they differ).
  def built_in(*classes, **named)
    classes.to_h { |name| [name, name] }.merge(named.transform_keys(&:to_s)).map do |app, class_name|
      described_class.registered!(app, class_name)
      described_class.include?(app)
    end
  end

  it 'has an app defined while the apps of Monadic Chat are loaded, by the name it is registered under' do
    define('Built In One')
    expect(described_class.include?('BuiltInOne')).to be(false)
    expect(built_in('BuiltInOne', BuiltInOneNamed: 'BuiltInOne')).to eq([true, true])
    expect(['BuiltInNone', '', nil].map { |name| described_class.include?(name) }).to all(be(false))
  end

  it 'has no app of the folder of the user, also when it takes the class of one that has been loaded or comes later' do
    define('BuiltInTwo')
    described_class.loading_users { %w[BuiltInTwo BuiltInThree BuiltInOwn].each { |name| define(name) } }
    define('BuiltInThree')
    expect(built_in('BuiltInTwo', 'BuiltInThree', 'BuiltInOwn')).to all(be(false))
  end

  it 'has no name that an app of the user is registered under too, in either order' do
    define('BuiltInFour')
    described_class.loading_users { define('BuiltInOther') }
    { 'BuiltInA' => %w[BuiltInFour BuiltInOther], 'BuiltInB' => %w[BuiltInOther BuiltInFour] }.each do |app, classes|
      classes.each { |class_name| described_class.registered!(app, class_name) }
      expect(described_class.include?(app)).to be(false)
    end
  end

  it 'has no app that is only a class, nor one whose definition failed' do
    expect { MonadicDSL.app('BuiltInBroken') { raise 'broken' } }.to raise_error('broken')
    expect(built_in('BuiltInBroken', 'BuiltInPlainClass')).to eq([false, false])
  end

  it 'has no app of the user that waited for one of Monadic Chat' do
    described_class.loading_users { define('BuiltInWaiting', base: 'BuiltInBase') }
    define('BuiltInBase')
    expect(built_in('BuiltInBase', 'BuiltInWaiting')).to eq([true, false])
  end

  it 'goes on with the apps of Monadic Chat after a file of the user failed' do
    expect { described_class.loading_users { raise 'broken' } }.to raise_error('broken')
    define('BuiltInAfter')
    expect(built_in('BuiltInAfter')).to eq([true])
  end
end
