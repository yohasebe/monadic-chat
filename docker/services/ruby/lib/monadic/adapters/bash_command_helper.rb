require 'shellwords'

module MonadicHelper
  # The package managers lib_installer runs, each as an argv (the names are
  # added after it).
  INSTALLERS = {
    "pip" => %w[pip install],
    "uv" => %w[uv pip install --no-cache],
    "apt" => %w[apt-get install -y]
  }.freeze

  # Installs packages in the Python container. The names are split into
  # words, each one argument (no shell reads them); a word that starts
  # with '-' is refused, so none is read as an option.
  def lib_installer(command: "", packager: "")
    installer = INSTALLERS[packager.to_s]
    return "Error occurred: Invalid packager: #{packager}. Supported: #{INSTALLERS.keys.join(', ')}" unless installer

    names = begin
              Shellwords.split(command.to_s)
            rescue ArgumentError
              []
            end
    return "Error occurred: Give the package names to install." if names.empty?
    return "Error occurred: Give package names only, not options." if names.any? { |name| name.start_with?("-") }

    send_command(command: [*installer, *names],
                 container: "python",
                 success: "The library has been installed successfully.\n",
                 success_with_output: "The install command has been has been executed with the following output:\n")
  end

  # Runs the model's command line in bash in the Python container: its
  # purpose is running a shell command (scripts/lint/shell_strings.allow).
  def run_bash_command(command: "")
    bash_command_in(command, nil)
  end

  # The same, in chdir (a folder in the container; the shared folder when
  # nil). Not a tool: the folder is the server's.
  def bash_command_in(command, chdir)
    send_command(command: command,
                 container: "python",
                 chdir: chdir,
                 success: "The command has been executed.\n",
                 success_with_output: "Command has been executed with the following output:\n")
  end
  private :bash_command_in
end
