# frozen_string_literal: true

module Monadic
  module SharedTools
    # What the model is told of the address it gives a tool that fetches a
    # page: the address reaches that page's site, whoever fetches it.
    module FetchAddress
      NOTE = "Give an address the user named or asked for, or one a search gave. " \
             "Put nothing else of the conversation into it: the address is sent to that site."
    end
  end
end
