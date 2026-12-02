# frozen_string_literal: true

namespace :lint do
  desc "Check docs/translations for deprecated model names"
  task :deprecated_models do
    Dir.chdir(PROJECT_ROOT) do
      system('npm run lint:deprecated-models') || abort('Deprecated model lint failed')
    end
  end

  desc "Check model lifecycle consistency across codebase"
  task :model_consistency do
    Dir.chdir(PROJECT_ROOT) do
      system('npm run lint:model-consistency') || abort('Model consistency check failed')
    end
  end

  # Anti-pattern lint rules (see docs_dev/developer/anti_pattern_lints.md).
  # Each rule fails the build when its baseline is exceeded; the suite is
  # intentionally split so a partial green/red is still actionable.

  desc "Check that no personal home-directory paths leak into source"
  task :personal_paths do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_personal_paths.rb') ||
        abort('Personal path lint failed (see docs_dev/developer/anti_pattern_lints.md)')
    end
  end

  desc "Check that commands are argv arrays, not shell strings built from values"
  task :shell_strings do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_shell_strings.rb') ||
        abort('Shell string lint failed (see docs_dev/developer/anti_pattern_lints.md)')
    end
  end

  desc "Check that fetch() calls to xhr-dependent routes set X-Requested-With"
  task :xhr_pair do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_xhr_pair.rb') ||
        abort('XHR pair lint failed (see docs_dev/developer/anti_pattern_lints.md)')
    end
  end

  desc 'Check that "/monadic/data" string literals stay inside the Environment helper'
  task :data_path_literals do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_data_path_literals.rb') ||
        abort('Data path literal lint failed (see docs_dev/developer/anti_pattern_lints.md)')
    end
  end

  desc 'Check that bare ws.send(...) callsites stay inside the monadic-ws.js helper'
  task :bare_ws_send do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_bare_ws_send.rb') ||
        abort('Bare ws.send lint failed (see docs_dev/frontend/safe_ws_send.md)')
    end
  end

  desc 'Check for top-level same-name window-delegation wrappers (classic-script shadowing)'
  task :global_shadow_delegation do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_global_shadow_delegation.rb') ||
        abort('Global shadow delegation lint failed: a top-level function/var wrapper overwrites the window global it delegates to (infinite recursion). Call window.NAME(...) directly instead.')
    end
  end

  desc 'Check for outbound http gem calls with no timeout (the gem has no default)'
  task :http_timeout do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_http_timeout.rb') ||
        abort('HTTP timeout lint failed: the http gem has no default timeout, so a silent peer hangs the thread forever. Build the client through Monadic::Utils::HttpClient (rest/generation/streaming/download).')
    end
  end

  desc 'Check that writes into the shared folder go through SharedPathGuard'
  task :shared_writes do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_shared_writes.rb') ||
        abort('Shared write lint failed: a raw write follows links in the shared folder. Write through Monadic::Utils::SharedPathGuard, or add an entry to scripts/lint/shared_writes.allow saying where it writes and why.')
    end
  end

  desc "Check that every tracked file matches scripts/lint/tracked_paths.allow"
  task :tracked_paths do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_tracked_paths.rb') || abort('Tracked path allow list failed')
    end
  end

  desc "Check that API credentials are sent in headers instead of URLs"
  task :api_key_urls do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/check_api_key_urls.rb') || abort('API key URL lint failed')
    end
  end

  desc "Verify each anti-pattern lint still detects its target via temp fixture"
  task :self_check do
    Dir.chdir(PROJECT_ROOT) do
      system('ruby scripts/lint/spec/check_self_test.rb') ||
        abort('Lint self-check failed: at least one rule no longer detects its target. See scripts/lint/spec/check_self_test.rb')
    end
  end

  desc "Run every anti-pattern lint rule plus the self-check meta-test"
  task :anti_patterns => [:tracked_paths, :personal_paths, :shell_strings, :xhr_pair, :data_path_literals, :bare_ws_send, :global_shadow_delegation, :http_timeout, :shared_writes, :api_key_urls, :self_check]
end
