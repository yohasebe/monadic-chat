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

The check (`AutoForge::PageCheck`) opens the page as the work screen runs it: both use `WorkScreen::SealedPage`, which holds everything that keeps a page off the network. The check has a browser session of its own, started with `--sealed` in a slot of its own (`BrowserOwner.with_job`) and closed however the check ends, so it touches neither the chat's browser nor the data of an application running there. It needs the server to run in its container, as the work screen does.

`WorkScreen::AppCheck` reads the browser's events in one task and takes its steps in another, each with a time limit: a page may never end a script, open dialogs without end, load itself again, or go elsewhere. `CheckFindings` says from which event each finding is taken. What could not be looked at is left out of the result; an empty list means that nothing was found.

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

## Running an application

`WORKBENCH_APP` (`workbench_handler.rb`) runs a project's page in the chat's browser:

- `WorkScreen::ProjectPage` reads the page: only `index.html` of a project of the session's chat.
- `WorkScreen::AppPage` is the page it runs in: a `SealedPage`, a browser context of its own with no network. It gives the browser the HTML itself; the address it uses exists nowhere and `PageInfo` tells it to nobody. The comment of `SealedPage` lists what keeps it off the network.
- `WorkScreen::AppVersions` runs when a reply ended or a deletion moved or put back files: it compares the saved page with the one shown, and opens, loads again, marks as newer (`AppPage#newer`, the band above the page) or closes the application. `AppPage#used?` says that the user acted on the version shown; it holds until the page is loaded again. The works of a chat run one after another and only the newest one changes anything.
- `BrowserOwner` keeps the application beside the page of the chat's browser. `view.window` is the one shown, and `view.app` is set while that is the application. `view.shown` is a number that changes each time what is shown does, also when the same application is loaded again. The stream, frozen frames, looks, turn pictures and the page's own requests (`WORKBENCH_APP`) compare it, so none of them acts on something else than what it was about.
- The user's requests are numbered as they arrive (`BrowserOwner.app_asked`), and only the newest one is carried out. Whether it still holds (`BrowserOwner::Request`) and that no reply runs is checked under the same lock as the switch.
- `WorkScreen::Components` (`components.js`) reads the buttons, fields, headings and texts in view of an application before and after the still that a freeze takes of it, and keeps those that are the same in both. The page asks what lies under its marks, shows it, and names it (a digest) with the message; `BrowserMarks` picks again from the marks it received and adds it to the picture's note only when it is the same. It goes with that message's request only: no reference, history or export holds it.
- `BrowserOwner.left_idle` is the application of a browser closed for being unused. `AppVersions` opens it again when a reply that left its message changed it: the file as the reply ends is another version than as it began (`AppVersions.begins`).
- `BrowserOwner.on_shown` tells when the application came to the front, went behind the page, was loaded again or ended.
- `BrowserGuard` goes on watching the page behind the application. What the application loads does not count as an act of the user on that page.

What shows or looks at the browser (the stream, `look_at_workbench`, the pictures of turns, marks) follows `view.window`. What acts on it for the AI (`BrowserTools`) is refused while the application is shown, and opening an address brings the page back to the front.

## Tests

- `spec/unit/shared_tools/page_opener_application_spec.rb`, `spec/unit/work_screen/app_in_browser_spec.rb`: running an application in the browser
- `spec/unit/apps/auto_forge_promises_spec.rb`: from the tools to the files, for each provider
- `spec/unit/apps/auto_forge_on_chat_spec.rb`: what the apps share with Chat
- `spec/unit/utils/text_edits_spec.rb`, `spec/unit/utils/code_reply_spec.rb`
- `spec/unit/work_screen/app_check_spec.rb`, `spec/unit/apps/auto_forge_page_check_spec.rb`: the check of a page
- `spec/integration/app_check_spec.rb`: the check in the Chrome of the Selenium container, and that no packet leaves it
