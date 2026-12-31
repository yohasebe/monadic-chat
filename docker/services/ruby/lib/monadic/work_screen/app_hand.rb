# frozen_string_literal: true

require 'English'
require_relative 'cdp'
require_relative 'input'
require_relative 'sealed_page'
require_relative 'app_steps'

module Monadic
  module WorkScreen
    # Presses, types and chooses in a web application the AI made, without
    # asking the user: on a page of the server's own that has no network
    # (SealedPage), and on nothing else. An ordinary page is operated by
    # PageControls, with the user's agreement; the application the user has
    # open (AppPage) is not operated by the AI.
    #
    # The page's side of it is one fixed script (SCRIPT) in a world of its
    # own, whose functions are called by name; what the model wrote is only
    # ever an argument of a call, or text that is typed.
    class AppHand
      SCRIPT = File.read(File.join(__dir__, 'app_hand.js'), encoding: 'UTF-8').freeze
      CALL = 'function (name, ...given) { return this[name](...given); }'
      FUNCTIONS = %w[list spot at holds focus selectAll selected typed choose put kept state mark changed].freeze
      WORLD_NAME = 'monadic-app-hand'

      # page: a SealedPage. limit: gives the seconds one answer may take.
      def initialize(page, limit)
        raise ArgumentError, 'only a sealed page is operated' unless page.instance_of?(SealedPage)

        @page = page
        @limit = limit
        world = command('Page.createIsolatedWorld', frameId: page.window, worldName: WORLD_NAME, grantUniveralAccess: false)
        made = command('Runtime.evaluate', expression: SCRIPT, contextId: world['executionContextId'], silent: true)
        @script = made.dig('result', 'objectId') or raise Cdp::Error, 'the script did not run'
      end

      # What the function of SCRIPT called name answers.
      def ask(name, *given)
        raise ArgumentError, "no function #{name}" unless FUNCTIONS.include?(name)

        said = command('Runtime.callFunctionOn', objectId: @script, functionDeclaration: CALL, returnByValue: true,
                                                 arguments: [name, *given].map { |value| { value: value } },
                                                 awaitPromise: false, userGesture: false, silent: true)
        raise Cdp::Error, 'the script failed' if said['exceptionDetails']

        said.dig('result', 'value')
      end

      def point_at(x, y)
        input(Input::MOUSE, x: x, y: y, modifiers: 0, type: 'mouseMoved', buttons: 0)
      end

      # Pressed and let go at x, y. The page may answer only once a dialog it
      # opens is closed, or never.
      def press(x, y)
        at = { x: x, y: y, modifiers: 0, button: 'left', clickCount: 1 }
        both({ **at, type: 'mousePressed', buttons: 1 }, { **at, type: 'mouseReleased', buttons: 0 }, Input::MOUSE)
      end

      def key(name)
        known = AppSteps::KEYS[name] || character(name)
        key = { key: known[:key] || name, code: known[:code], windowsVirtualKeyCode: known[:vk], modifiers: known[:modifiers] || 0 }
        down = known[:text] ? { type: 'keyDown', text: known[:text], unmodifiedText: known[:text] } : { type: 'rawKeyDown' }
        both({ **key, **down }, { **key, type: 'keyUp' }, Input::KEY)
      end

      # Typed in place of what is selected.
      def type(text)
        text.empty? ? key('Delete') : input(Input::TEXT, text: text)
      end

      private

      # What was put down is let go of, however the page takes it.
      def both(down, up, method)
        input(method, **down)
      ensure
        $ERROR_INFO ? @page.notify(method, **up) : input(method, **up)
      end

      def character(name)
        capital = name.match?(/[A-Z]/)
        { code: name.match?(/\d/) ? "Digit#{name}" : "Key#{name.upcase}", vk: name.upcase.ord, text: name,
          modifiers: capital ? Input::SHIFT : 0 }
      end

      def input(method, **params)
        Input.checked!(method, params)
        command(method, **params)
      end

      def command(method, **params) = @page.command(method, within: @limit.call, **params)
    end
  end
end
