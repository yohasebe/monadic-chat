# JupyterLab Integration

Monadic Chat can start JupyterLab, an environment for data analysis and visualization with Python, in the Python container.

## Installing JupyterLab

JupyterLab is an install option of the Python container, off by default.

1. Stop Monadic Chat and open **Actions → Install Options**
2. Turn on **JupyterLab** and save
3. Choose **Actions → Build Python Container**

Without it, **Open JupyterLab** and **Open in JupyterLab** are disabled. The AI makes, runs and shows notebooks without JupyterLab.

## Launching JupyterLab

Choose **Actions → Open JupyterLab** in the Monadic Chat console: JupyterLab starts when it is not running, and opens in your browser. The menu item is available while Monadic Chat is running with JupyterLab installed.

JupyterLab also starts when you open a notebook from the page: click a notebook's link in the conversation, or **Open in JupyterLab** under a notebook shown in the [work screen](../basic-usage/web-interface.md#work-screen). The page says that JupyterLab is starting, and opens the notebook once it is ready. Opening a chat from the history, or the AI making and running a notebook, does not start JupyterLab.

- JupyterLab opens at `http://127.0.0.1:8889`, reachable only from your computer
- JupyterLab asks for a token made anew each time it starts. Monadic Chat opens it with the token; the address without it shows a login page

![The Actions menu](../assets/images/figures/menu-actions.svg)

JupyterLab starts in the shared folder (`/monadic/data`), so the files you place in `~/monadic/data` are available there.

## Stopping JupyterLab

Choose **Actions → Stop JupyterLab**. JupyterLab keeps running when you close its browser tab, and it stops when Monadic Chat stops.

## Using the Jupyter Notebook App

In the Jupyter Notebook app, you ask the AI agent in the chat for a notebook. The agent can:

- Make a notebook in the chat's folder (`conversations/…/work/` in the shared folder) and run it
- Read the results of its cells, correct the cells that raise errors and run it again
- Add, change, move, and delete cells

The notebook is shown on the [work screen](../basic-usage/web-interface.md#work-screen) with the outputs of its cells, including plots. Name a cell by the number shown there. [Chat](../apps/chat-apps.md#chat) makes notebooks in the same way, once you allow running code in the chat.

The agent changes and runs the notebooks made in the chat you are in. A chat you continue from the history keeps its notebooks. A notebook of your own that you put on the work screen is read, not changed or run.

Each run starts a new kernel, runs the cells from the top and stops at the first one that raises an error. To stop a run, click **Cancel**.

The Jupyter Notebook app is available for OpenAI, Anthropic, Gemini, Meta, and xAI.

## Tips for Using JupyterLab

- **Saved files**: Files saved in `/monadic/data` are kept in `~/monadic/data` on your computer
- **Python packages**: `!uv pip install --no-cache package_name` in a notebook cell installs a package that stays until the container is recreated, for example by a rebuild or an update. To keep packages across rebuilds, see [Python Container](python-container.md)
- **Terminal**: The Terminal in JupyterLab opens a shell in the Python container

## Japanese Text in Plots

Japanese text in matplotlib plots is displayed with the Noto Sans CJK JP font installed in the Python container.

For example, the labels in this code are displayed in Japanese:

```python
import matplotlib.pyplot as plt

plt.plot([1, 2, 3], [1, 4, 2])
plt.title('日本語のタイトル')
plt.xlabel('横軸')
plt.ylabel('縦軸')
plt.show()
```

## Related Apps

- **Code Interpreter**: runs Python code directly in the chat, without opening JupyterLab
- **Jupyter Notebook**: creates and edits Jupyter notebooks through the chat
- Both apps use the same Python environment as JupyterLab
