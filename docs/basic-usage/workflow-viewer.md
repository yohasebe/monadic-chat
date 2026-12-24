# Workflow Viewer

The Workflow Viewer draws a live diagram of the currently selected app: how your input flows through the system prompt and model to the response, and which tools, agents, and features the app can use. Open it from the **Workflow Viewer** control in the System Settings screen.

## Display modes

| Mode | Button | Behavior |
|------|--------|----------|
| Hidden | eye-slash icon | The viewer is closed. |
| In Panel | window icon | The diagram is embedded in the settings area (default). |
| Floating | arrow-out icon | The diagram opens as a movable, resizable panel. |

The toolbar inside the viewer provides Zoom out, Zoom in, Fit to view, Save as SVG, and Close.

## Reading the diagram

Nodes are color-coded by role — the legend at the bottom lists the categories (Input/Response, Speech (STT/TTS), Prompt, Model, Tool, Agent, Feature, Context). The vertical spine shows the conversation flow (input → prompt → model → response, plus speech input/output when enabled); side nodes show the app's tools, agents, features, and Monadic context schema.

The diagram follows the current settings:

- **Behavior** — how the AI works with you, joined to the system prompt it adds to: the one chosen, or the one the app always works by.
- **System Prompt** — lists the additional system prompt when you have written one. Click the node for an excerpt of the app's prompt.
- **Model** — the reasoning effort, for models where it can be chosen, and whether thinking is shown. Click the node for the other parameters.

### Tools and skill groups

The app's own tools and its shared skill groups are in two nodes, each closed at first and showing the number of its tools. Click a node to list what it holds, a group to expand or collapse it, and the node's heading to close it.

- **Tools (Always)** — the tools offered to the AI from the start.
- **Tools (Conditional)** — the app can reach these tools, but they are offered to the AI only after it requests them with `request_tool` (see [Tool Groups](../advanced-topics/tool-groups.md)).
- **🔓 (unlocked)** — the conversation has already unlocked this conditional group; its tools are available for the rest of the session.
- **✓** — an individual tool that has been unlocked this session.

When the AI unlocks a skill mid-conversation, the diagram updates automatically, so the chart always reflects the session's actual capability set. Unlocked skills are also saved with a session export and restored on import.

### Which apps can extend their tools?

Each app has its own set of skill groups it can request (for app developers, see [Tool Groups](../advanced-topics/tool-groups.md)).

- **Library retrieval** (`library_search`) is added automatically as a conditional skill to tool-capable apps (except apps that turn it off) and is offered to the AI, without a `request_tool` request, while **Sources the AI can use** in Settings allows it (on by default). With it comes `library_list`, which lists what the Library holds.

If a skill group appears in neither node, the app cannot acquire it — asking the AI to request it will not succeed.
