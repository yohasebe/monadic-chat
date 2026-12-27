# frozen_string_literal: true

# Image Generator: pictures made and edited by the image model of the
# provider, on Chat of each provider.
module ImageGenerator
  ICON = "fa-regular fa-image"

  DESCRIPTION = {
    "en" => 'Generate images from text descriptions. <a href="https://yohasebe.github.io/monadic-chat/#/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ja" => 'テキスト説明から画像生成。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "zh" => '从文本描述生成图像。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ko" => '텍스트 설명에서 이미지 생성. <a href="https://yohasebe.github.io/monadic-chat/#/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "es" => 'Generar imágenes desde descripciones de texto. <a href="https://yohasebe.github.io/monadic-chat/#/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "fr" => 'Générer des images à partir de descriptions textuelles. <a href="https://yohasebe.github.io/monadic-chat/#/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "de" => 'Bilder aus Textbeschreibungen generieren. <a href="https://yohasebe.github.io/monadic-chat/#/apps/image-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>'
  }.freeze

  # What the app adds to the system prompt of Chat. How the tools are called
  # is said with the tools (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Making and editing images

    In this app you make images from the user's descriptions, and edit images on the work screen.

    - A new image: use `create_image`. A change to an image ("make it brighter", "add a tree"): use `edit_image` with the item the user means. When the user names none, that is the image in view on the work screen, or else the one that came last
    - When an image on the work screen has a drawing on it, or a whiteboard is drawn on an image, the drawing shows where to change it: say in the prompt what change it asks for
    - To combine images, or to use one as a reference, edit the main one and give the others with it. When the look of a reference is to be kept, say so in the prompt
    - An image the user wants edited goes on the work screen: they put it there, or you open it there from the shared folder. Never ask them to save one
    - Pass on the user's description in their own words. Do not soften, extend or judge it: the image model makes its own checks. Make the image from a short description as it is, without asking for more
    - The user can name the image model, the size or proportions, and the quality. Keep to a choice they made earlier in the conversation. When a model does not take what was asked for, say so and let the user choose: do not change the model yourself
    - When it fails, say why. Do not try again unless the user asks
  TEXT
end
