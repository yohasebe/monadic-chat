# frozen_string_literal: true

require 'json'
require_relative '../shell'
require_relative '../utils/error_formatter'

module Monadic
  module Workspace
    # Runs a notebook from the top in a new kernel of the chat's Python
    # environment (Packages) and gives it back with what its cells left. The
    # kernel is that environment's Python, whatever kernel the notebook
    # names. The run stops at the first cell that raises an error. The
    # notebook goes in on stdin and comes back on stdout: the container
    # writes no notebook file.
    module NotebookRun
      # Seconds for all the cells together, and for the start and the end of
      # the kernel beside them.
      CELLS_SECONDS = 600
      MARGIN_SECONDS = 60
      # Characters of output kept in the notebook, with LINE_CHARS for each
      # line beside its text (a notebook writes a line as an entry of its
      # own). With the cells it stays a file the work screen draws
      # (SharedFolderPreview::RENDER_LIMIT).
      OUTPUT_CHARS = 7_000_000
      LINE_CHARS = 20

      # state: :ran, :raised (cell), :over_time (cell), :died (cell) or
      # :failed (detail); cell: its number from 1; cut: outputs were left out.
      Result = Struct.new(:state, :notebook, :cell, :cut, :detail, keyword_init: true)

      # What the kernel prints outside the cells' outputs goes nowhere:
      # stdout carries the result only.
      SCRIPT = <<~'PY'
        import json, os, signal, sys, time
        out = os.fdopen(os.dup(1), "w", encoding="utf-8")
        quiet = os.open(os.devnull, os.O_WRONLY)
        os.dup2(quiet, 1)
        os.dup2(quiet, 2)
        result = {"state": "failed"}
        try:
            import nbformat
            from jupyter_client.kernelspec import KernelSpec, KernelSpecManager
            from jupyter_client.manager import AsyncKernelManager
            from nbclient import NotebookClient
            from nbclient.exceptions import CellExecutionError, CellTimeoutError, DeadKernelError

            limit = time.monotonic() + int(sys.argv[1])
            most, line = int(sys.argv[2]), int(sys.argv[3])
            at = [None]
            groups = set()

            def started(cell, cell_index):
                at[0] = cell_index + 1
                groups.add(manager.provisioner.pgid)

            class Specs(KernelSpecManager):
                def get_kernel_spec(self, name):
                    return KernelSpec(argv=[sys.executable, "-m", "ipykernel_launcher", "-f", "{connection_file}"],
                                      display_name="Python 3", language="python")

            class Client(NotebookClient):
                kept = 0
                cut = False

                def process_message(self, msg, cell, cell_index):
                    if msg["msg_type"] in ("stream", "display_data", "execute_result"):
                        said = json.dumps(msg["content"], default=str)
                        self.kept += len(said) + line * said.count("\\n")
                        if self.kept > most:
                            self.cut = True
                            return None
                    return super().process_message(msg, cell, cell_index)

            nb = nbformat.reads(sys.stdin.read(), as_version=4)
            manager = AsyncKernelManager(kernel_spec_manager=Specs())
            client = Client(nb, km=manager,
                            timeout_func=lambda cell: max(1, int(limit - time.monotonic())),
                            on_cell_start=started,
                            resources={"metadata": {"path": os.getcwd()}})
            try:
                client.execute()
                result["state"] = "ran"
            except CellExecutionError:
                result["state"] = "raised"
            except CellTimeoutError:
                result["state"] = "over_time"
            except DeadKernelError:
                result["state"] = "died"
            finally:
                # The kernel, and what its cells left running, end here.
                for group in groups - {None}:
                    try:
                        os.killpg(group, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
            if result["state"] != "ran":
                result["cell"] = at[0]
            result["cut"] = client.cut
            result["notebook"] = json.loads(nbformat.writes(nb))
        except Exception as e:
            result = {"state": "failed", "detail": f"{type(e).__name__}: {e}"[:500]}
        json.dump(result, out)
        out.close()
      PY

      STATES = %w[ran raised over_time died failed].freeze

      module_function

      # notebook: the notebook (a Hash); dir: the folder it runs in, relative
      # to the shared folder; env: the chat's environment (Packages.with_env).
      def call(notebook, dir:, env:)
        python = File.join(env.fetch('VIRTUAL_ENV'), 'bin/python')
        stdout, stderr, status = Shell.exec(
          container: :python, argv: [python, '-I', '-c', SCRIPT, CELLS_SECONDS, OUTPUT_CHARS, LINE_CHARS],
          workdir: File.join(Shell::SHARED_VOLUME, dir), env: env, stdin: JSON.generate(notebook),
          timeout: CELLS_SECONDS + MARGIN_SECONDS, log: false, stop_left: true
        )
        return failed(stderr) unless status.success?

        read(JSON.parse(stdout))
      rescue Shell::TimedOut
        Result.new(state: :over_time)
      rescue JSON::ParserError
        failed('the run gave no result')
      end

      def read(said)
        state = said['state'] if said.is_a?(Hash) && STATES.include?(said['state'])
        return failed(said.is_a?(Hash) ? said['detail'] : nil) if state.nil? || state == 'failed'

        Result.new(state: state.to_sym, notebook: said['notebook'], cell: said['cell'], cut: said['cut'] == true)
      end

      def failed(detail)
        Result.new(state: :failed, detail: Monadic::Utils::ErrorFormatter.scrub_identifiers(detail.to_s.strip.lines.last.to_s))
      end
    end
  end
end
