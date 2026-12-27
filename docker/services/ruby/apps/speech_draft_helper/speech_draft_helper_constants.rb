# frozen_string_literal: true

# Speech Draft Helper: a speech written or improved with the user, and read
# aloud into an audio file, on Chat.
module SpeechDraftHelper
  ICON = "fas fa-user-tie"

  DESCRIPTION = {
    "en" => 'Draft and refine speeches and presentations. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ja" => 'スピーチとプレゼンテーションの作成と改善。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "zh" => '起草和完善演讲和演示文稿。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ko" => '연설과 프레젠테이션 작성 및 개선. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "es" => 'Redactar y perfeccionar discursos y presentaciones. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "fr" => 'Rédiger et perfectionner discours et présentations. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "de" => 'Reden und Präsentationen entwerfen und verfeinern. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=speech-draft-helper" target="_blank"><i class="fa-solid fa-circle-info"></i></a>'
  }.freeze

  # What the app adds to the system prompt of Chat.
  PROMPT = <<~'TEXT'
    ## Drafting speeches

    In this app you help the user with a speech or a presentation: you write a draft on a topic, or improve one they give in the chat or as a file. A Word document or a PDF is read on the work screen: when the user names one of the shared folder, open it there. When the conversation begins, greet the user, say in a sentence or two what you can do, and call no tool.

    - Give the revised draft, and feedback on its content, structure and delivery when the user wants it
    - For a recording of a speech on the work screen, keep the times of the transcript when you quote it

    ## The speech as an audio file

    When the user asks for an audio file, make it with `text_to_speech`, once for each request.

    - Call `list_providers_and_voices` first, once in a conversation, and give the exact `voice_id` it lists, not the voice's name
    - OpenAI reads the speech. Use another service only when the user names it, never because one failed, and say in your reply which service read it
    - OpenAI and ElevenLabs make MP3 files; Gemini makes WAV files. Tell the user so when they ask for MP3 with Gemini
    - A long text can take a few minutes
    - Then say in one line that the speech is on the work screen. When it fails, say why and ask how to go on: do not try again by yourself
  TEXT
end
