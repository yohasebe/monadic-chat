# Auto Forge Internals

Auto Forge (MDSL `display_name` "Auto Forge") is Chat of the same provider (`based_on`) with tools that keep applications as projects of the chat. The chat model writes the files itself.

## Files

All in `apps/auto_forge/`:

| File | Holds |
|------|-------|
| `auto_forge_*.mdsl` | The app of each provider: its model and settings, where they differ from Chat's |
| `auto_forge_constants.rb` | Icon, descriptions, the tool definitions (`TOOLS`) and the prompt added to Chat's with the rules for a page and a script, the same for every provider |
| `auto_forge_tools.rb` | The tools (`AutoForgeTools`), the same for every provider |
| `auto_forge_projects.rb` | Where projects are, finding and making them, and what is recorded for deleting a turn |
| `auto_forge_writer.rb` | Taking a page or a script only when it is whole, and saving |
| `auto_forge_page_check.rb` | The check of a page in the Selenium container |

## Tools

| Tool | Does |
|------|------|
| `generate_application` | Saves the whole file given as a new project, or as the new file of the newest one of the name (or the one of the folder named); `start_over` makes another. A new project is told to be a page or a script from its first line when `kind` is not given |
| `list_projects` | Lists the chat's projects with their files |
| `add_project_file` | Saves a text file that goes with a command-line tool |
| `debug_application` | Opens the page of a web project and gives errors, warnings and the loading time; the screenshot goes on the work screen. With `steps` it operates the page first |

The check (`AutoForge::PageCheck`) opens the page as the work screen runs it: both use `WorkScreen::SealedPage`, which holds everything that keeps a page off the network. The check has a browser session of its own, started with `--sealed` in a slot of its own (`BrowserOwner.with_job`) and closed however the check ends, so it touches neither the chat's browser nor the data of an application running there. It needs the server to run in its container, as the work screen does.

`WorkScreen::AppCheck` reads the browser's events in one task and takes its steps in another, each with a time limit: a page may never end a script, open dialogs without end, load itself again, or go elsewhere. `CheckFindings` says from which event each finding is taken. What could not be looked at is left out of the result; an empty list means that nothing was found.

### Operating the page

`steps` are read as a whole before anything is opened (`WorkScreen::AppSteps`): a wrong one means that none is done. `WorkScreen::AppOperation` does them on the page of the check, `AppParts` finds the part a step names, and `AppHand` is what acts:

- `AppHand` takes a `SealedPage` and nothing else. That is why no consent is asked for: the page has no network, no saved data and nobody else in it. An ordinary page is operated by `PageControls` after the user agreed, and the application the user has open (`AppPage`) is not operated by the AI.
- `app_hand.js` is the page's side, one fixed script in an isolated world. Its functions are called by name; what the model wrote is only ever an argument (`Runtime.callFunctionOn`) or typed text. Presses, keys and text go as input events through `Input.checked!`; only the value of a select, slider, date or color is set by the script.
- A part is named by its label, the words on it or `#id`. A name that fits none or several does nothing, and the parts that could be meant are told. The part is looked at again right before it is pressed, with the pointer on it: still there, still of that name, enabled, not covered. One that does not come to rest is not pressed.
- `AppOperation` lists what each `result` means. What changed on the page since the step began, its errors and its dialogs are told with it, however it ended. What a password field was given or holds is not told. Nothing is repeated. After a step that did not succeed, or once the page is another, the others are not done.
- Dialogs are closed; `confirm` and `prompt` are accepted when the step says so, `AppCheck::ACCEPTED` times at most. The file chooser is cancelled (`SealedPage`).

`debug_application` is one of the tool names that make `ContainerDependencies` start the Selenium container.

## Writing a file

1. The model gives the whole file as `content`. A call that was cut off does not run (`ToolRun#read_arguments`).
2. The content must be a page from its doctype to `</html>`, or a script with its `#!` line and something after it; a fence around the whole is taken off (`Monadic::Utils::CodeReply`). Otherwise nothing is saved.
3. A file that is there must be as a model of the chat last read or wrote it (`Workspace::SeenFiles`: a digest per path, noted by the shared file tools and by `Writer`): what the user changed meanwhile is not written over, and the model is told to read it again. It is compared right before it is written, once the project is kept; one that is gone by then is not made again, and a file added to a project is written only while nothing has its name.
4. The file is written inside `Made.making` (a new project) or `Revision.changing` (one that is there). Both record first, so that a stopped reply leaves nothing half made, write nothing that could not be recorded, and take the record back when the write fails.

A part of a file is changed with the shared tool `edit_file_in_shared_folder`, which replaces a text found exactly once (`Monadic::Utils::TextEdits`) and keeps the whole project as it was first (`ChatFiles.for_change`). It does not check that a page or a script is whole afterwards.

The sentence a call begins with (`say`) is shown while the file is still being written, where the reply is streamed (`ToolRun#say_while_coming`).

## Projects

A project is a folder `<chat folder>/auto_forge/<name>_<YYYYMMDD_HHMMSS>/`. `Projects.create` records it with `Workbench::Made`; `Projects.changing` keeps it with `Workbench::Revision`. Files are read and written through `SharedPathGuard`, and a folder or script that is a link is not taken for a project.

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
- `spec/unit/work_screen/app_steps_spec.rb`, `spec/unit/work_screen/app_operation_spec.rb`, `test/frontend/app-hand-browser.test.js`: operating a page
- `spec/integration/app_check_spec.rb`: the check in the Chrome of the Selenium container, and that no packet leaves it
