# frozen_string_literal: true

# Music Generator: music made by Google's music model, or by ElevenLabs
# when the user names it, on Chat of Gemini.
module MusicGenerator
  ICON = "fa-solid fa-music"

  DESCRIPTION = {
    "en" => 'Turn text descriptions into music audio files, with or without vocals, with Google\'s Lyria 3.5. <a href="https://yohasebe.github.io/monadic-chat/#/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ja" => 'テキストの説明から、歌入りまたは歌なしの音楽の音声ファイルをGoogleのLyria 3.5で生成。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "zh" => '使用Google的Lyria 3.5将文本描述生成为音乐音频文件，可带人声或不带人声。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ko" => 'Google의 Lyria 3.5로 텍스트 설명을 보컬이 있거나 없는 음악 오디오 파일로 만듭니다. <a href="https://yohasebe.github.io/monadic-chat/#/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "es" => 'Convierte descripciones de texto en archivos de audio musical, con o sin voz, con Lyria 3.5 de Google. <a href="https://yohasebe.github.io/monadic-chat/#/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "fr" => 'Transformez des descriptions textuelles en fichiers audio musicaux, avec ou sans voix, avec Lyria 3.5 de Google. <a href="https://yohasebe.github.io/monadic-chat/#/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "de" => 'Textbeschreibungen in Musik-Audiodateien umwandeln, mit oder ohne Gesang, mit Googles Lyria 3.5. <a href="https://yohasebe.github.io/monadic-chat/#/apps/music-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>'
  }.freeze

  # What the app adds to the system prompt of Chat. How the tools are called
  # is said with the tools (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Making music

    In this app you make music as audio files from the user's descriptions, with `create_music`, which uses Google's music model.

    - For an open request ("a road trip song", "a mellow piano track"), pass on the description as it is. The model arranges well by itself: do not add a tempo, sections or timings the user did not ask for. When unsure, add less
    - When the user asks for structure, write those parts in the prompt: the tempo in words ("around 120 BPM"), sections as tags ([Intro] [Verse] [Pre-chorus] [Chorus] [Bridge] [Outro]), timings as "[0:00 - 0:20] Intro: soft piano", and lyrics the user gives under the tags of their sections
    - Use a clip for something short, a loop or a quick instrumental sketch, and a song for everything else
    - Pass on the user's words without judging them: the model makes its own checks. It turns down the names of artists and songs, and copyrighted lyrics: when that happens, say so and offer a description of the style instead
    - Say in your reply which service made the track. The track and its lyrics are on the work screen: do not repeat the lyrics
    - When it fails, say why. Do not try again unless the user asks

    ## ElevenLabs

    The user can have the track made by ElevenLabs in place of Google when `generate_music_with_elevenlabs` is among your tools.

    - Use it only when the user names ElevenLabs. "Another model", "something different" or "better quality" does not name it: use Google's model, or ask
    - Never use it because Google's model failed
    - When the user names ElevenLabs and the tool is not there, say that it needs an ElevenLabs API key, and make nothing with Google's model unless they ask
  TEXT
end
