# Jupyter Notebook Architecture

## Notebooks Made in a Chat

The `notebooks` group (`lib/monadic/shared_tools/notebooks.rb`) has two tools, `make_notebook` and `change_notebook`. Chat offers them under the permission to run code (`Monadic::Utils::CodeRunConsent`); the Jupyter Notebook app (`apps/jupyter_notebook/`) is a preset of Chat with the group open from the start.

- A notebook is written to the chat's work folder and shown on the work screen. Only notebooks the chat made are changed or run; the model reads any notebook with `look_at_workbench`, which numbers the cells from 1 as the tools do.
- A run (`lib/monadic/workspace/notebook_run.rb`) starts a new kernel in the Python container with the chat's packages, runs every cell from the top and stops at the first error. The notebook goes in on stdin and comes back on stdout; the container writes no notebook file. The kernel's process group is ended with the run.
- The results of a changed cell that was not run again are cleared.
- A notebook that changed on disk during a run is not overwritten.

## Tests

- `spec/unit/shared_tools/notebooks_spec.rb`, `spec/unit/workspace/notebook_run_spec.rb`
