require 'shellwords'

module MonadicHelper
  # The package managers lib_installer runs, each as an argv (the names are
  # added after it).
  INSTALLERS = {
    "pip" => %w[pip install],
    "uv" => %w[uv pip install --no-cache],
    "gem" => %w[gem install --no-document],
    "apt" => %w[apt-get install -y]
  }.freeze

  # Installs packages in the Python container. The names are split into
  # words, each one argument (no shell reads them); a word that starts
  # with '-' is refused, so none is read as an option.
  def install_names(command, packager)
    installer = INSTALLERS[packager.to_s]
    return "Error occurred: Invalid packager: #{packager}. Supported: #{INSTALLERS.keys.join(', ')}" unless installer

    names = begin
              Shellwords.split(command.to_s)
            rescue ArgumentError
              []
            end
    return "Error occurred: Give the package names to install." if names.empty? || names.any?(&:empty?) || names.any? { |name| name.include?("\0") }
    return "Error occurred: Give package names only, not options." if names.any? { |name| name.start_with?("-") }

    names
  end
  private :install_names

  # Management commands come from the image, never a chat's bin folder.
  # -I keeps pip from being looked up in the folder it runs in.
  def install_packages(names, packager, env)
    python = File.join(env.fetch('VIRTUAL_ENV'), 'bin', 'python')
    program, *args = INSTALLERS.fetch(packager)
    argv = case program
           when 'pip' then [python, '-I', '-m', 'pip', *args]
           when 'uv' then ['/usr/local/bin/uv', *args, '--python', python]
           else ["/usr/bin/#{program}", *args]
           end
    send_command(command: [*argv, *names], env: packager == 'apt' ? {} : env,
                 container: "python",
                 success: "The library has been installed successfully.\n",
                 success_with_output: "The install command has been executed with the following output:\n")
  end
  private :install_packages

  # Runs the model's command line in bash in the Python container: its
  # purpose is running a shell command (scripts/lint/shell_strings.allow).
  def run_bash_command(command: "")
    bash_command_in(command, nil)
  end

  # The same, in chdir (a folder in the container; the shared folder when
  # nil). Not a tool: the folder is the server's.
  def bash_command_in(command, chdir, env: {})
    send_command(command: command,
                 container: "python",
                 chdir: chdir, env: env,
                 success: "The command has been executed.\n",
                 success_with_output: "Command has been executed with the following output:\n")
  end
  private :bash_command_in
end
