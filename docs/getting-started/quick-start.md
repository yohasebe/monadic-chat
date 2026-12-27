# Quick Start Tutorial

This tutorial will help you get started with Monadic Chat quickly. You'll learn the basics and try some key features.

?> **Note**: If this is your first time running Monadic Chat, initial Docker container setup will take additional time (10-30 minutes depending on your system). Subsequent starts are much faster.

## Prerequisites

- Docker is installed and running (see [Installation Guide](installation.md))
- Monadic Chat is installed and running
- You have at least one API key (OpenAI recommended for this tutorial)

## Step 1: Initial Setup

### 1.1 Open Settings

1. Click the **Settings** button in the console
2. Select **API Keys** in the sidebar

### 1.2 Add Your API Key

1. Paste your OpenAI API key (it starts with `sk-`) into the `OPENAI_API_KEY` field
2. Click **Save** at the bottom of the sidebar

### 1.3 Start Monadic Chat

Click **Start** in the console and wait until the **System** status shows **Started**.

<!-- ![Settings Panel](../assets/images/settings-panel.png ':size=600') -->

?> **No API key yet?** Get one from [OpenAI Platform](https://platform.openai.com/api-keys)

## Step 2: Your First Chat

### 2.1 Select the Chat App

1. Click the **Browser** button in the console. The web interface opens
2. From the app menu, select **Chat** under the OpenAI group

### 2.2 Start Chatting

Try these example messages:

```
Hello! Tell me about artificial intelligence and its applications.
```

You should see a response about AI and its various uses.

Setup is complete at this point — Monadic Chat is working. The rest of this page is a tour of features you can try in any order, or skip.

### 2.3 Try Web Search

1. Choose the Chat app (web search is on unless it is turned off in Settings, **General › Sources the AI can use**)
2. Ask a current question:

```
What are the latest developments in AI this week?
```

The AI will search the web and provide current information.

## Step 3: Explore Context Management

### 3.1 Try Chat

1. From the app menu, select **Chat**
2. Have a conversation about planning a trip:

```
I want to plan a 5-day trip to Tokyo. Can you help me create an itinerary?
```

3. Continue the conversation:

```
I'm interested in technology and anime. Can you adjust the recommendations?
```

4. Open `notes/context.md` in the chat's folder from the **Files** tab to see what is being tracked

### 3.2 Understanding Session State

The Chat app keeps a context alongside the conversation. Deleting a turn takes back what that turn added:
- **Topics**: Main subjects discussed
- **People**: Names of people mentioned
- **Notes**: Important facts and preferences to remember

## Step 4: Working with Files

### 4.1 Try the Library :id=_41-try-knowledge-base

1. Select an app such as **Chat** from the app menu
2. Open the **Library** tab of the sidebar, and click **Import file**
3. Pick a Markdown / PDF / Office (.docx/.xlsx/.pptx) / source-code file
4. Once the import completes, ask the AI questions about the content (e.g., "summarise the imported document")

### 4.2 Generate and Save Content

1. Ask the AI to create something:

```
Can you write a short Python script that generates a Fibonacci sequence?
```

2. Copy the code with the copy icon on the message, or save the whole conversation with **Export** in **Session Controls** in the header

## Step 5: Code Execution

### 5.1 Try Code Interpreter

1. Select **Code Interpreter** from the app menu
2. Ask it to run some code:

```
Can you create a simple bar chart showing the population of the 5 largest cities in the world?
```

3. The AI will write and execute Python code, showing you the results

## Next Steps

Now that you've tried the basics, explore more features:

- **Voice Chat**: Try voice conversations with speech input/output
- **Image Generator**: Create images with AI (requires image generation API access)
- **Jupyter Notebook**: Interactive coding environment
- **Mermaid Grapher**: Create diagrams and flowcharts

Browse [all available apps and provider capabilities](../basic-usage/basic-apps.md), or create your own with [Monadic DSL](../advanced-topics/monadic_dsl.md).

## Tips for Success

1. **Save your conversations**: Use **Export** in **Session Controls** in the header to save a chat as a JSON file, or **Make a document of this chat** in the **Library** tab to keep it in the Library as a document. The exported file carries the app's parameter settings as well, so importing it restores them
2. **Check the logs**: If something goes wrong, the console shows what happened
3. **Run the same task on different providers**: Most apps exist in several provider variants, so the same prompt can be compared side by side — see [Comparing Providers](../reference/providers.md#comparing-providers)

## Getting Help

- **Built-in Help**: Ask the AI about Monadic Chat itself (features, troubleshooting and usage) in Chat or most other apps: it reads Monadic Chat's manual. Install the help data from **Help Data** in the **Actions** section of the settings window first; see [The Manual and Wikipedia in Apps](../basic-usage/basic-apps.md#manual-and-wikipedia)
- **FAQ**: Check [Frequently Asked Questions](../faq/faq-settings.md) for common issues

---

🎉 **Congratulations!** You've completed the Monadic Chat quick start tutorial. Enjoy exploring the many features and possibilities!