# Image Generator

Generate and edit images from natural-language descriptions using provider image models.

![Image Generator app icon](../assets/icons/image-generator.png ':size=40')

Generate images from text descriptions, and edit images on the work screen. Image Generator is available with OpenAI, Google Gemini, and xAI (Grok). It is [Chat](chat-apps.md) with the image tools open from the start.

A generated image is saved in the chat's folder (`conversations/` in the shared folder) and shown in the [work screen](../basic-usage/web-interface.md#work-screen); the reply shows one line with its path in the shared folder. One image is made per request. The image stays in the work screen while you go on: ask for changes, and it is edited. **Save** under the image in the work screen saves a copy anywhere you choose. If an image's file is changed, moved or deleted in the shared folder, the work screen says so, and that image is no longer shown, edited or saved.

## Image Editing

To edit an image, describe the changes you want in natural language. If you do not say which image to edit, the AI takes the image in view on the work screen, or else the one that came last. The edited image is a new one; the first stays as it is.

For example, after generating an image, you can say:
- "Make the sky a sunset orange"
- "Add a cat sitting in the window"
- "Change the sign to read 'Hello World'"

To edit an image of your own, put it on the [work screen](../basic-usage/web-interface.md#work-screen), or name a file of the shared folder and the AI opens it there. To combine images or use one as a reference, put them all on the work screen and say what each is for.

To show where and what to change, draw on the image: under the image in the work screen, **Draw on it** makes a whiteboard with the image laid under it (see [Work Screen](../basic-usage/web-interface.md#work-screen)). Mark the place with arrows, circles or words, and ask for the change while the whiteboard is shown: the image and the whiteboard with your drawing are sent together, the drawing as a guide to the change, and the marks are left out of the new image. A whiteboard must be shown in your tab. The images of the work screen sent for an edit are kept in the chat's folder (`sent/`) and removed when no message of the chat names them.

## Options by Provider

Name what you want in the request; what you leave out is the model's default.

- **OpenAI**: the image model, the size, the quality, the output format (PNG, JPEG, or WebP), a transparent background, and the compression level. Up to 16 images for editing.
- **Google Gemini**: the image model, an aspect ratio, and a resolution (1K, 2K, or 4K). Up to 14 images for editing.
- **xAI (Grok)**: the image model, an aspect ratio, and the quality. Up to 5 images for editing.

A request that fails is not sent again, to that model or to another; the reply says why.
