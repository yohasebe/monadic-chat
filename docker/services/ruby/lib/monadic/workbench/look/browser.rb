# frozen_string_literal: true

require_relative '../../work_screen'
require_relative '../../work_screen/page_info'
require_relative '../../work_screen/snapshot'
require_relative '../../shared_tools/browser_guard'
require_relative '../../history/outside_text'

module Monadic
  module Workbench
    module Look
      # What a look gives of the chat's browser on the work screen: a
      # picture of the viewport of the window the tools act on, taken now
      # (WorkScreen::Snapshot), with the page's title and its address (only
      # http(s), without user information, query or fragment); of an
      # application running there, its name and its file. Both are what
      # the browser said near the moment of the picture, not proof that they
      # belong to it.
      module Browser
        module_function

        # The picture of the browser that item (selected by caller's tab)
        # is, before deadline: the parts of an observation, with the
        # binding checked again by holds (a lambda) before it is kept.
        def look(item, caller, deadline, snapshot: WorkScreen::Snapshot)
          unless WorkScreen.available?
            raise Refused.new('browser_unavailable', 'the browser cannot be looked at here')
          end

          view = MonadicSharedTools::BrowserOwner.view(caller.chat_id)
          unless view && view.instance == item.dig('browser', 'instance') && view.epoch == caller.epoch
            raise Refused.new('changed', 'the browser on the work screen is closed or another one now')
          end
          raise Refused.new('drawing', 'the browser has no window to look at yet') unless view.window

          local_page!(caller.chat_id, nil, view.window)
          if MonadicSharedTools::BrowserOperator.operating?(caller.chat_id)
            raise Refused.new('user_operating', 'the user is operating the browser now; it is looked at once they finish')
          end

          binding = WorkScreen::BrowserBinding.of(view, caller.tab, caller.generation)
          shot = snapshot.take(binding, deadline: deadline)
          local_page!(caller.chat_id, shot[:url], view.window)
          image = ImageValue.checked(shot[:png], source: 'workbench_browser')
          Monadic::History::OutsideText.note(caller.request_id)
          { name: view.app ? title(view.app.name) : title(shot[:title]), path: view.app&.path || address(shot[:url]), image: image, crop: shot[:crop],
            holds: -> { binding.broken.nil? && !MonadicSharedTools::BrowserOperator.operating?(caller.chat_id) } }
        rescue WorkScreen::Snapshot::Failed => e
          raise Refused.new(REASONS.include?(e.reason) ? e.reason : 'browser_unavailable', e.message)
        end

        # Refused while the browser shows a page on an address that is not
        # public (one the user opened): nothing of it is looked at.
        def local_page!(chat, url, window)
          return unless MonadicSharedTools::BrowserGuard.local_page?(chat, url, window: window)

          raise Refused.new('local_page', 'the browser shows a page on a local or private network that the user ' \
                                          'opened; it is not looked at')
        end

        # The page's title and address as the agent is told of them
        # (WorkScreen::PageInfo).
        def title(text)
          WorkScreen::PageInfo.title(text)
        end

        def address(url)
          WorkScreen::PageInfo.address(url)
        end
      end
    end
  end
end
