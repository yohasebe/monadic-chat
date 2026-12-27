# frozen_string_literal: true

# Video Generator: videos made by the video model of the provider, on Chat
# of each provider.
module VideoGenerator
  ICON = "fa-solid fa-film"

  DESCRIPTION = {
    "en" => 'Generate videos from text descriptions. <a href="https://yohasebe.github.io/monadic-chat/#/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ja" => 'テキスト説明からビデオ生成。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "zh" => '从文本描述生成视频。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ko" => '텍스트 설명에서 비디오 생성. <a href="https://yohasebe.github.io/monadic-chat/#/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "es" => 'Generar videos desde descripciones de texto. <a href="https://yohasebe.github.io/monadic-chat/#/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "fr" => 'Générer des vidéos à partir de descriptions textuelles. <a href="https://yohasebe.github.io/monadic-chat/#/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "de" => 'Videos aus Textbeschreibungen generieren. <a href="https://yohasebe.github.io/monadic-chat/#/apps/video-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>'
  }.freeze

  # What the app adds to the system prompt of Chat. How the tools are called
  # is said with the tools (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Making videos

    In this app you make short videos from the user's descriptions, and from images on the work screen.

    - A video from a description: use `create_video`. When the user wants an image animated ("this image", the one in view, one they name), give that image as the item: it becomes the first frame, and the prompt describes the motion
    - Give an image only when the user asks for it to start the video. For another video from the same image, give the same item again
    - Pass on the user's description in their own words. Do not soften, extend or judge it: the video model makes its own checks
    - The user can say the length, the proportions (tall for phones, wide) and what else the tool takes. When something they ask for is not offered, say what is, before making the video
    - When it fails, say why. Do not try again unless the user asks
  TEXT
end
