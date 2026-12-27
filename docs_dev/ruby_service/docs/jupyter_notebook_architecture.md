# Jupyter Notebook Architecture

## Notebooks Made in a Chat

The `notebooks` group (`lib/monadic/shared_tools/notebooks.rb`) has two tools, `make_notebook` and `change_notebook`. Chat offers them under the permission to run code (`Monadic::Utils::CodeRunConsent`); the Jupyter Notebook app (`apps/jupyter_notebook/`) is a preset of Chat with the group open from the start.

- A notebook is written to the chat's work folder and shown on the work screen. Only notebooks the chat made are changed or run; the model reads any notebook with `look_at_workbench`, which numbers the cells from 1 as the tools do.
- A run (`lib/monadic/workspace/notebook_run.rb`) starts a new kernel in the Python container with the chat's packages, runs every cell from the top and stops at the first error. The notebook goes in on stdin and comes back on stdout; the container writes no notebook file. The kernel's process group is ended with the run.
- The results of a changed cell that was not run again are cleared.
- A notebook that changed on disk during a run is not overwritten.

## The `jupyter_operations` Group

`lib/monadic/shared_tools/jupyter_operations.rb` and `lib/monadic/adapters/jupyter_helper.rb` edit notebooks cell by cell and start and stop JupyterLab, for apps that import the group.

- `create_jupyter_notebook` adds the time to the name; later calls use the name it returned. The notebook used last is kept in the session state, read by `${NOTEBOOK}`.
- A cell is `{ "cell_type": "code" | "markdown", "source": "…" }`; indexes start at 0.
- `add_jupyter_cells(run: true)` reads the cells back after the run and reports each cell with an error in its result.

## Tests

- `spec/unit/shared_tools/notebooks_spec.rb`, `spec/unit/workspace/notebook_run_spec.rb`
- `spec/unit/adapters/jupyter_helper_spec.rb`, `spec/integration/jupyter_advanced_features_spec.rb`, `spec/integration/jupyter_controller_integration_spec.rb`, `spec/e2e/jupyter_operations_spec.rb`
