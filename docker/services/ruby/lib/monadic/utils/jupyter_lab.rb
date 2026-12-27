# frozen_string_literal: true

require 'erb'
require_relative '../shell'
require_relative '../workspace/shared_folder'

module Monadic
  module Utils
    # JupyterLab in the Python container: its address on this machine, the
    # address of a notebook in it, and starting it when the user opens a
    # notebook (run_jupyter.sh starts one server at a time and waits until
    # it answers). Nothing else starts it. JupyterLab is an install option of
    # the Python container, and asks for the token of its start.
    module JupyterLab
      # Published on this machine only.
      HOST = '127.0.0.1'
      # Longer than run_jupyter.sh waits (its lock, then the server's
      # answer): the script gives up first, so a server another request
      # started is never stopped because this one ran out of time.
      START_LIMIT = 120
      PATH_MAX = 1024
      # What run_jupyter.sh ends with when the image has no JupyterLab.
      NOT_INSTALLED = 3

      module_function

      # Whether the install option is on. The image has JupyterLab once the
      # Python container was rebuilt with it.
      def chosen?
        defined?(CONFIG) && CONFIG['PYOPT_JUPYTERLAB'].to_s.strip.casecmp?('true')
      end

      def base_url
        port = (defined?(CONFIG) && CONFIG['JUPYTER_PORT']) || ENV['JUPYTER_PORT'] || '8889'
        "http://#{HOST}:#{port}"
      end

      def notebook_url(path, token)
        "#{base_url}/lab/tree/#{path.split('/').map { |part| ERB::Util.url_encode(part) }.join('/')}?token=#{token}"
      end

      # The path when it names a notebook file of the shared folder, reached
      # without a link and spelled as the folder lists it; nil otherwise.
      def notebook_path(value)
        text = value.to_s
        return nil if text.empty? || text.length > PATH_MAX || !text.downcase.end_with?('.ipynb')

        item = Monadic::Workspace::SharedFolder.entry(text)
        item && item[:kind] == 'file' ? text : nil
      rescue Monadic::Workspace::SharedFolder::Invalid
        nil
      end

      # Starts JupyterLab unless it answers: its token once it answers,
      # :not_installed when the image has none, nil when it did not start.
      def start
        _out, _err, status = Monadic::Shell.exec(container: :python, argv: %w[run_jupyter.sh run], timeout: START_LIMIT)
        return (:not_installed if status.exitstatus == NOT_INSTALLED) unless status.success?

        out, _err, status = Monadic::Shell.exec(container: :python, argv: %w[run_jupyter.sh token], timeout: START_LIMIT, log: false)
        token = out.to_s.strip
        token if status.success? && token.match?(/\A[\w-]{32,}\z/)
      rescue StandardError
        nil
      end
    end
  end
end
