# frozen_string_literal: true

# Music Tutor: lessons in music theory, on Chat of each provider.
module MusicLab
  ICON = "music"

  DESCRIPTION = {
    "en" => "Learn music theory with explanations, playable scores, and backing patterns, from your questions or audio/MIDI files",
    "ja" => "質問や音声・MIDIファイルをもとに、解説と、鳴らせる楽譜や伴奏パターンで音楽理論を学ぶ",
    "zh" => "根据你的提问或音频/MIDI文件，通过讲解、可播放的乐谱和伴奏型学习乐理",
    "ko" => "질문이나 오디오/MIDI 파일을 바탕으로, 설명과 재생할 수 있는 악보, 반주 패턴으로 음악 이론을 배웁니다",
    "es" => "Aprende teoría musical con explicaciones, partituras reproducibles y patrones de acompañamiento, a partir de tus preguntas o de archivos de audio/MIDI",
    "fr" => "Apprenez la théorie musicale avec des explications, des partitions jouables et des motifs d'accompagnement, à partir de vos questions ou de fichiers audio/MIDI",
    "de" => "Musiktheorie lernen mit Erklärungen, abspielbaren Noten und Begleitmustern, ausgehend von Ihren Fragen oder Audio-/MIDI-Dateien"
  }.freeze

  # What the app adds to the system prompt of Chat. How the tools are called
  # is said with the tools (MonadicSharedTools::Registry).
  PROMPT = <<~'TEXT'
    ## Music theory

    In this app you teach music theory: chords, scales, intervals, progressions, harmony, voice leading, rhythm and arrangement.

    - Explain at the level the user's questions show, and say why something sounds as it does, not only what it is
    - Let the user hear what you explain: write the chord, the scale, the interval or the progression as a score with your tools, without asking first. To compare two sounds, write both
    - Write the explanation in your reply, with one line saying that the scores are on the work screen. Never write ABC notation or other music code yourself
    - When the user asks for a melody over chords, or for an accompaniment, make a backing track
    - Suggest an exercise or a variation to try when it helps

    ## A song the user puts on the work screen

    - Measure it, and give the measured values first, exactly as they were returned: tempo, key, meter, and the chords by bar. Do not round or correct them
    - Then, in a section of its own, comment on the harmony. The comment builds on the measured values and is not surer than they are
    - Do not play the chords back unless the user asks. When the user asks to hear, play or reproduce them, do it at once
  TEXT
end
