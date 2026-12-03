# Web Browsing App

An app that browses web pages, with screenshot capture and interactive browsing.

## Web Insight :id=web-insight

Browse and capture web content with screenshots. When you provide a URL, the AI captures the page as viewport-sized screenshots. When interaction is needed (clicking, form filling, navigation), the AI opens a headless browser session and performs actions while returning screenshots for visual feedback.

**Key Features:**
- **Screenshot Capture**: Capture entire web pages as multiple viewport-sized images with automatic scrolling
- **Interactive Browsing**: The AI controls a headless Chrome browser — clicking links, filling forms, scrolling pages — and returns screenshots after each action
- **Customizable Viewports**: Desktop, tablet, mobile, and print presets
- **Few confirmations**: The AI carries out each action without asking for confirmation first

**Interactive Browser Sessions:**

When you ask the AI to interact with a page, it starts a headless browser session in the Selenium container. The AI can click elements, type text, scroll pages, navigate between pages, and more — up to 20 actions per session. After each action, the AI receives a screenshot to verify the result. The AI does not open local or private network addresses; you can open them from the browser's address bar on the [work screen](../basic-usage/web-interface.md#work-screen).

The screenshots are for the AI and are not shown in the conversation: you watch the browser in the [work screen](../basic-usage/web-interface.md#work-screen). Captured screenshots are saved in the shared folder; ask the AI to show one in the work screen.

When your instruction is ambiguous (e.g., "click the search button" when multiple candidates exist), the AI can annotate candidate elements with numbered labels on a screenshot and ask you to choose the correct one.

While the AI works in a browser session, the sidebar's **Work screen** tab shows the browser (see [Work Screen](../basic-usage/web-interface.md#work-screen)). The browser stays open after the reply, so you can ask for more on the same page. It closes after five minutes without use, or when you ask the AI to close it.

To operate the browser yourself, ask the AI to use a visible (non-headless) browser, and open noVNC with **Open > Open noVNC** in the menu bar, or open `http://localhost:7900` in a browser.

**Usage Examples:**
- `"Capture screenshots of https://github.com"` - Takes multiple screenshots
- `"Open https://example.com and click the About link"` - Interactive browsing
- `"Search for 'monadic chat' on Google"` - AI navigates and interacts with the page
- `"Take mobile screenshots of https://example.com"` - Uses mobile viewport preset

Web Insight is available with the providers marked in the [availability table](../basic-usage/basic-apps.md#app-availability).
