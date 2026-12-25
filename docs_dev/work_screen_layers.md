# The Layers of the Work Screen

The work screen is a desk the user and the AI share. This page says where its items are, when they move, what the AI is told of them and how an item of an earlier turn comes back. The code is in `docker/services/ruby/lib/monadic/workbench/`: `board.rb` (the items and their moves), `turn_records.rb` (what a turn's card shows later), `observation.rb` (what the AI is told) and `channel.rb` (what the page is sent). The public description is "The Work Screen and Its Tabs" in `docs/basic-usage/ai-tools.md`.

The figures are made by `scripts/generate_work_screen_figures.py`.

## The three places of files

![The places of files on the work screen](/assets/images/work-screen/layers.svg)

| Place (`Board::PLACES`) | Holds | The user | The AI |
|---|---|---|---|
| `current` (Now) | What the speaker of this turn placed, at most `NOW_LIMIT` items | Sees it in **Files** | Is told each item; reads one with `look_at_workbench` |
| `latest` (Latest) | What the last turn that placed files put there | Sees it in **Files** | The same as Now |
| `stash` (put away) | Everything older | Sees it in the view of a turn that had it | Is told the id, name and kind of files; must bring one into Now to read it |

- The files move only when Now holds a file as a turn ends (`shift!`): Now becomes Latest, and what was in Latest is put away. A turn of text only, or one that only drew or browsed, moves no file.
- A file that arrives after its turn ended goes to Latest when no later turn placed files, and is put away otherwise (`late_layer!`).
- Putting an item away or removing it never deletes the file of the shared folder. A file the user uploaded and took off before sending goes to the chat's `trash` folder (`UploadCopy`).
- The page has no list of what is put away. "Put away" and "drawer" are names of the code and of what the AI is told.

## When a turn ends

![What happens to the work screen as a turn ends](/assets/images/work-screen/turn.svg)

A turn ends twice in an exchange: when the user's message is accepted (`begin_reply`), and when the reply ends (`end_reply`). Each time, under the board's lock, the desk is written as the turn's record, then the files move. The AI is told of the desk after the user's files moved, so what the user placed for this message is in Latest, and what the reply places is in Now.

While a reply runs, only the AI changes the desk; a change by the user is refused (`BUSY`).

A turn's record (`turns/<request>.<user|agent>.json` in the chat's workbench folder) holds the items of Now and Latest as they were drawn, how many were put away, and the tab in front. It is deleted with the turn's message.

## The whiteboard and the browser

![What turns leave of the whiteboard and the browser](/assets/images/work-screen/kept.svg)

The open whiteboard and the open browser stay in Now from turn to turn. What a turn leaves of them is put away at once:

- A turn that changed the whiteboard leaves a **state**: a copy of the board, with an image the page makes. A turn that only looked at it leaves none.
- A turn that used the browser leaves a **page**: its title and address, with a picture. The same page looking the same is kept once.

The newest `DRAWER_LIMIT` states and as many pages can be brought back. Older ones are retired (`retire!`): they are shown only by the turns that name them, and their files move to the chat's `trash` folder when no turn does (`sweep_retired!`, `DrawerTrash`).

## What the AI is told

`Observation.for_request` is made once, when the message is accepted, and kept with the request. It gives:

| Part | Content |
|---|---|
| `items` | The items of Now and Latest, with place, kind, name, status and who placed them |
| `attention`, `selected`, `in_view` | The tab the user had in front, the item opened there and what of it is in view |
| `marks` (on an item) | How many marks the user sent on it |
| `put_away` | The put-away files by id, name and kind |
| `whiteboard_states`, `bookmarks` | How many states and pages are kept |
| `changes` | What happened since the last reply: who did what to which item |

It never holds the content of an item. The AI reads an item when it needs to (`look_at_workbench`), finds what was put away by a part of its name (`find_on_workbench`) and brings a file into Now (`show_on_workbench` with its id). An app's `desk` setting (`desk.rb`) decides which kinds of items and which of these tools it has.

## Back from an earlier turn

The view of an earlier turn (`Channel.turn_view`) is only to look at. An item that can return carries `way_back`, which `Board#way_back` works out from the present board:

| `action` | For | The button | What the page sends |
|---|---|---|---|
| `bring` | A file that is put away | **Return to the present work screen** | `WORKBENCH_ACTION` with `bring` |
| `restore` | The whiteboard, unless it is still in that state | **Return the whiteboard to this state** | `WORKBENCH_WHITEBOARD_RESTORE` |
| `page` | The browser, with an address to open | **Open this page again** | `WORKBENCH_BOOKMARK_OPEN` |

- An item without `way_back` has no button: it is on the desk already, was retired, or is no longer on the board.
- A file comes back as it is now. A state is restored after the board as it was is kept as a state.
- `way_back` only names an action. The server checks each message as it does for the other buttons of the work screen: the chat, the tab, a running reply, the limit of Now and, for a page, the address.
