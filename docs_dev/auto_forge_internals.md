# Auto Forge Internals

Auto Forge (MDSL `display_name` "Auto Forge") is Chat of the same provider (`based_on`) with tools that have a code agent write applications. The chat model talks with the user and writes the request; the code agent of the same provider writes the file.

## Files

All in `apps/auto_forge/`:

| File | Holds |
|------|-------|
| `auto_forge_{openai,claude,grok}.mdsl` | The app of each provider: its model and settings, and the tool definitions |
| `auto_forge_constants.rb` | Icon, descriptions and the prompt added to Chat's, the same for every provider |
| `auto_forge_tools.rb` | The tools (`AutoForgeTools`), and a module for each provider whose `forge_code(prompt)` calls its code agent |
| `auto_forge_projects.rb` | Where projects are, finding and making them, and what is recorded for deleting a turn |
| `auto_forge_writer.rb` | What the code agent is asked, how its answer is read, and saving |
| `auto_forge_page_check.rb` | The check of a page in the Selenium container |

## Tools

| Tool | Does |
|------|------|
| `generate_application` | Makes a project, or changes the newest one of the name (or the one of the folder named); `start_over` makes another |
| `list_projects` | Lists the chat's projects with their files |
| `add_project_file` | Has a text file written that goes with a command-line tool |
| `debug_application` | Opens the page of a web project and gives errors, warnings and the loading time; the screenshot goes on the work screen |

The check (`debug_html.py` in the Python container) opens the page from a `data:` address, so that it can show no other file, in a Chrome started without a network (`NO_NETWORK`) and reads Chrome's log for errors.

`debug_application` is one of the tool names that make `ContainerDependencies` start the Selenium container.

## Writing a file

1. Every answer of the code agent must end with a line of its own (`Writer::END_LINE`). It is taken as a comment or a string of the file too. An answer without it was cut off, and nothing of it is used.
2. A new file: the code agent is given the rules for a page or a script, and the request. A page must have its `</html>` and a script its `#!` line.
3. A change: the code agent is given the file as it is. It answers with blocks (`TextEdits::BLOCK_FORM`) or with the whole file. `Monadic::Utils::TextEdits` replaces each part only where it is found exactly once; a block that is not whole refuses them all. When a part does not fit, the agent is asked once more for the whole file.
4. Before saving, the file must still be as it was when the agent was asked: what the user changed meanwhile is not written over.
5. The file is written inside `Made.making` (a new project) or `Revision.changing` (one that is there). Both record first, so that a stopped reply leaves nothing half made, write nothing that could not be recorded, and take the record back when the write fails.

`Monadic::Utils::CodeReply` takes code out of an answer (fences, sentences around it).

A small change can also be made by the chat model itself with the shared tool `edit_file_in_shared_folder`, which keeps the whole project as it was first (`ChatFiles.for_change`).

## Projects

A project is a folder `<chat folder>/auto_forge/<name>_<YYYYMMDD_HHMMSS>/`. `Projects.create` records it with `Workbench::Made`; `Projects.before_change` keeps it with `Workbench::Revision`. Files are read and written through `SharedPathGuard`, and a folder or script that is a link is not taken for a project.

## Tests

- `spec/unit/apps/auto_forge_promises_spec.rb`: from the tools to the files, for each provider
- `spec/unit/apps/auto_forge_on_chat_spec.rb`: what the apps share with Chat
- `spec/unit/utils/text_edits_spec.rb`, `spec/unit/utils/code_reply_spec.rb`
- `spec/integration/apps/auto_forge_debug_integration_spec.rb`: the page check with the Selenium container
