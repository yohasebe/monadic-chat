# frozen_string_literal: true

require "set"

module MonadicDSL
  # Which apps come with Monadic Chat, as they are defined and registered.
  # A name an app of the user's folder takes too is the user's.
  module BuiltInApps
    @built_in = Set.new
    @users = Set.new
    @apps = {}
    @loading_users = false

    class << self
      # The files loaded in the block are of the user's folder.
      def loading_users
        @loading_users = true
        yield
      ensure
        @loading_users = false
      end

      # The definition of an app (by its class) is read, and was read whole.
      def begun!(class_name)
        @users << class_name.to_s if @loading_users
      end

      def defined!(class_name)
        @built_in << class_name.to_s unless @loading_users
      end

      # The app of a class is registered under its name.
      def registered!(app_name, class_name)
        built_in = @built_in.include?(class_name.to_s) && !@users.include?(class_name.to_s)
        @apps[app_name.to_s] = built_in && @apps.fetch(app_name.to_s, true)
      end

      # Whether the app registered under the name comes with Monadic Chat.
      def include?(app_name)
        @apps.fetch(app_name.to_s, false)
      end
    end
  end
end
