# frozen_string_literal: true

require_relative '../../lib/monadic/utils/shared_path_guard'
require_relative '../../lib/monadic/utils/selenium_helper'
require_relative '../../lib/monadic/shared_tools/browser_owner'
require_relative '../../lib/monadic/work_screen'
require_relative '../../lib/monadic/work_screen/app_check'
require_relative '../../lib/monadic/work_screen/project_page'

module AutoForge
  # Opens a project's page as the work screen runs it, in a browser session
  # of its own, and says what came of it (WorkScreen::AppCheck). The chat's
  # own browser, and an application running in it, are not touched.
  class PageCheck
    include Monadic::Utils::SeleniumHelper

    class Unavailable < StandardError; end

    REFUSED = { 'too_large' => 'The page is too large to open.' }.freeze
    PICTURE = 'autoforge_debug_%s.png'

    # path: the page's, from the shared folder. steps: what to do on it
    # (AppSteps.read's), or nil. AppCheck's result, with
    # screenshot (a path as path is) in place of its picture.
    def call(path, chat:, steps: nil)
      raise Unavailable, 'The browser is reached only when Monadic Chat runs in its container.' unless Monadic::WorkScreen.available?

      page = Monadic::WorkScreen::ProjectPage.read(path, { Monadic::Workspace::Chats::SESSION_KEY => chat })
      missing = check_selenium_or_error
      raise Unavailable, missing.values_at(:error, :suggestion).compact.join(' ') if missing

      found = in_session { |session| Monadic::WorkScreen::AppCheck.run(session, page.html, steps: steps) }
      picture = found.delete(:picture)
      picture ? with_picture(found, picture, path) : found
    rescue Monadic::WorkScreen::ProjectPage::Refused => e
      raise Unavailable, REFUSED.fetch(e.reason, 'The page is not there, or is not a page of this chat.')
    rescue MonadicSharedTools::BrowserOwner::Refused, Monadic::WorkScreen::AppCheck::Unavailable => e
      raise Unavailable, e.message
    end

    private

    # Yields a browser session started for this check, in a slot of its own,
    # and closes it however the check ends.
    def in_session
      owner = MonadicSharedTools::BrowserOwner
      owner.with_job do |name_session|
        started = owner.result_of(owner.navigator(['--action', 'start', '--managed', '--sealed'], capture: false)) || {}
        session = started['session_id'] or raise Unavailable, started['error'] || 'The browser did not start.'
        begin
          name_session.call(session)
          yield(session)
        ensure
          owner.close_quietly(session)
        end
      end
    end

    # What was found is told also when its picture could not be saved.
    def with_picture(found, picture, path)
      found.merge(screenshot: saved(picture, path))
    rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
      found.merge(errors: found[:errors] + ['The picture of the page could not be saved. That is no fault of the page.'])
    end

    # The picture as a new file beside the page.
    def saved(picture, path)
      stamp = Time.now.strftime('%Y%m%d_%H%M%S_%L')
      beside = File.join(File.dirname(path), format(PICTURE, stamp))
      Monadic::Utils::SharedPathGuard.write_file!(File.join(Monadic::Utils::Environment.data_path, beside), picture,
                                                  mode: 'wb', replace: false, strict: true)
      beside
    end
  end
end
