# Workflow Viewer — Internal Architecture

The Workflow Viewer visualises each MDSL app's internal pipeline as an interactive node graph using maxGraph. It is rendered inside an inline collapsible panel below the app selector.

## Node Types

| Type | Heading | Position | Colour | Description |
|------|---------|----------|--------|-------------|
| `input` | User Input | Flow (center) | Blue | Shows input types (Text, Image, PDF) |
| `prompt` | System Prompt | Flow (center) | Purple | Expandable to show prompt excerpt; lists the additional system prompt when there is one |
| `behavior` | Behavior: its name | Side (left of System Prompt) | Purple | Read from the `#behavior` select: the value, and whether the app fixes it (the select is disabled) |
| `model` | Model name | Flow (center) | Green | The chosen reasoning effort and thinking display; expandable to show parameters |
| `response` | Response | Flow (center) | Blue | Shows output types (Text Output, HTML Output) |
| `toolGroup` | Tools (Always), Tools (Conditional) | Side (right of Model) | Orange | One box per visibility, closed at first; collapsible tool groups inside |
| `agent` | Agent name | Side (right of Model) | Red | Expandable to show backend model |
| `feature` | Features | Side (right of Model) | Grey | Enabled feature flags |
| `history` | Message History | Side (left of Response) | Yellow | Always present; conversation loop source |

### Current Settings

`SHOWN_SETTINGS` names the controls the diagram reads (`behavior`, `reasoning-effort`, `show-thinking`, `own-instructions`). A `change` event of one of them draws the diagram again, as does `fillBehaviors`.

### Message History

**Message History** (`type: 'history'`): Always present. Represents the conversation log. Has a feedback edge to User Input. No arrow from Response (infrastructure, not directional).

## Layout Algorithm

### Three-Phase Rendering

1. **Phase 1** — Insert all nodes and flow edges into the graph
2. **Phase 2** — Run `HierarchicalLayout` on flow nodes only (side nodes hidden)
3. **Phase 3** — Position side nodes relative to their parent flow node, then resolve overlaps

### Overlap Resolution

After Phase 3 positioning, `resolveOverlaps(cellMap, graphData)` runs:

- Collects all nodes and marks flow nodes as immovable, side nodes as movable
- Iteratively (max 10 passes) sorts by Y, checks pairwise horizontal+vertical overlap
- Pushes overlapping side nodes downward by `OVERLAP_GAP` (12px)
- Stops when no movement occurs (stable state)

This prevents expanded nodes (e.g., tall Tools or expanded Model) from overlapping with adjacent nodes.

### Feedback Edges

The `feedbackEdges` array creates an L-shaped orthogonal route from the Message History node back to User Input, offset 40px left of the leftmost node.

## Real-time Highlighting

`setStage(stage)` highlights nodes progressively along the flow chain:

| Stage | Active Nodes | Edge Animation |
|-------|-------------|----------------|
| `input` | Input | — |
| `prompt` | Input, Prompt | Input→Prompt |
| `model` | Input, Prompt, Model | Input→Prompt→Model |
| `tools` | Input, Prompt, Model, Tools | + Model→Tools |
| `response` | Input, Prompt, Model, Response | Input→Prompt→Model→Response |
| `done` | (all cleared) | — |

## Label Formatting

`titleCase()` handles display labels with acronym awareness:

```javascript
var ACRONYMS = { pdf: 'PDF', html: 'HTML', api: 'API', url: 'URL', tts: 'TTS', stt: 'STT', abc: 'ABC' };
```

- Input/output types: `titleCase` applied (e.g., "pdf" → "PDF", "text" → "Text")
- Feature names: `titleCase` after underscore-to-space conversion
- Tool/agent names: Same treatment

## Backend Integration

### Graph API (`GET /api/app/:name/graph`)

Returns JSON with app pipeline data. Key normalization in `wv_extract_features`:

- `pdf_upload` is normalized to `pdf` (matching `BadgeBuilder.normalize_feature_names`)
- `input_types` also checks this alias for PDF capability detection

### Feature Flags

`wv_extract_features` checks these flags: `websearch`, `image`, `pdf`, `jupyter`, `mermaid`, `abc`, `image_generation`, `easy_submit`, `auto_speech`, `initiate_from_assistant`. Only truthy values appear in the Features node.

## Files

| File | Role |
|------|------|
| `public/js/monadic/workflow-viewer.js` | Main IIFE module (graph data, rendering, interaction) |
| `public/css/workflow-viewer.css` | Styles, animations, dark theme |
| `test/frontend/workflow-viewer.test.js` | Jest tests with maxGraph mock |
| `lib/monadic.rb` | Backend graph API endpoint and feature extraction |
