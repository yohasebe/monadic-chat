# frozen_string_literal: true

require 'json'
require 'digest'
require 'set'
require_relative '../utils/provider_capabilities'

# analyze_media: the analysis of a video or an audio file the user put in
# the Files area of the work screen, in every app whose desk allows it
# (Workbench::Desk `media`, closed while `files` is false), on the chat's
# own provider only. A video's frames are described by the provider's
# default vision model while its speech is transcribed by the provider's own
# speech-to-text; an audio file gets the timed transcript. Its run is kept in
# a run folder of the chat's folder, and a later call on the same file in the
# same chat, with the same provider and models, takes it from there.
module MonadicSharedTools
  module Media
    TOOL = 'analyze_media'
    # Characters of the transcript put in the result; the rest is in the run
    # folder.
    TRANSCRIPT_CHARS = 40_000
    # What a run folder keeps for a later call (see Tools#media_reuse).
    RECORD = 'media.json'
    LABELS = { 'openai' => 'OpenAI', 'anthropic' => 'Claude', 'google' => 'Gemini', 'xai' => 'Grok' }.freeze
    NOT_HERE = "Error: this chat's provider cannot analyze video or audio."
    DEFAULT_QUESTION = 'Describe what happens in the video.'
    # A time the model gives for start or end: seconds (90, 90.5), or
    # minutes:seconds (1:30) or hours:minutes:seconds (1:02:03), each with
    # at most three decimals.
    SECONDS = /\A(\d{1,5})(?:\.(\d{1,3}))?\z/
    CLOCK = /\A(?:(\d{1,2}):)?(\d{1,3}):([0-5]\d)(?:\.(\d{1,3}))?\z/
    TIME_FORM = 'seconds (90) or minutes:seconds (1:30)'
    # Said when a part was asked for and the chat's speech-to-text cannot
    # give times.
    UNTIMED_PART = 'a part is transcribed only with times, which this chat cannot make'

    class BadPart < StandardError; end

    module_function

    # The part of the file start and finish name (as the model gave them),
    # as [start, end] seconds (end nil: to the end), or nil for the whole.
    # Raises BadPart for a time that is not one, or a start not before the end.
    def part(start, finish)
      from = seconds(start, 'start')
      to = seconds(finish, 'end')
      return nil if to.nil? && (from.nil? || from.zero?)
      raise BadPart, 'start must be before end' if to && (from || 0) >= to

      [from || 0.0, to]
    end

    # A time given as seconds (a number, or text as SECONDS or CLOCK), in
    # seconds; nil when not given.
    def seconds(value, name)
      return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)
      if value.is_a?(Numeric)
        raise BadPart, "#{name} must be #{TIME_FORM}" unless value.real? && value.finite? && !value.negative?

        return value.to_f
      end

      text = value.to_s.strip
      if (m = SECONDS.match(text))
        return "#{m[1]}.#{m[2] || 0}".to_f
      end
      m = CLOCK.match(text) or raise BadPart, "#{name} must be #{TIME_FORM}"
      (m[1].to_i * 3600) + (m[2].to_i * 60) + "#{m[3]}.#{m[4] || 0}".to_f
    end

    # Refuses a part not within a file of duration seconds.
    def check_part!(part, duration)
      return unless part

      start, finish = part
      raise BadPart, "start is at or after the end of the file (#{clock(duration)})" if start >= duration
      raise BadPart, "end is after the end of the file (#{clock(duration)})" if finish && finish > duration
    end

    # MM:SS (H:MM:SS from an hour on) of seconds, rounded down.
    def clock(seconds)
      Monadic::Utils::TimedTranscription.clock(seconds.floor)
    end

    # The provider of the chat of session in app (an APPS key; the
    # session's app when not given), as ProviderCapabilities names it, or nil.
    def provider_of(session, app = nil)
      params = session.respond_to?(:[]) ? session[:parameters] : nil
      app ||= params.respond_to?(:[]) ? (params['app_name'] || params[:app_name]) : nil
      found = defined?(APPS) && app ? APPS[app.to_s] : nil
      settings = found.respond_to?(:settings) ? found.settings : nil
      return nil unless settings.respond_to?(:[])

      Monadic::Utils::ProviderCapabilities.normalize(settings[:provider] || settings['provider'])
    end

    # analyze_media while the chat's provider cannot run it (no video
    # analysis of its own, or no key).
    def closed_tool_names(session, app = nil)
      offered = !Monadic::Utils::ProviderCapabilities.resolve(:video, provider_of(session, app)).key?(:error)
      offered ? Set.new : Set[TOOL]
    end

    def label(provider)
      LABELS.fetch(provider, provider.to_s)
    end

    # Whole lines of text up to TRANSCRIPT_CHARS, and a note on where the
    # rest is when it was cut.
    def cut(text, kept_in)
      return text if text.length <= TRANSCRIPT_CHARS

      kept = text[0, TRANSCRIPT_CHARS]
      kept = kept[0, kept.rindex("\n")] if kept.include?("\n")
      "#{kept}\n(Cut here: #{text.length - kept.length} more characters of the transcript are in #{kept_in}.)"
    end

    # One line for the log: what ran and how it ended, never what was said
    # or shown, nor a file's name.
    def log(provider:, model:, kind:, outcome:, started:, reused:)
      return unless defined?(CONFIG) && CONFIG['EXTRA_LOGGING']

      seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
      puts "[Media] provider=#{provider} model=#{model} kind=#{kind} outcome=#{outcome} reused=#{reused} seconds=#{seconds}"
    end
  end
end

require_relative '../agents/video_analyze_agent'
require_relative '../agents/audio_transcription_agent'
require_relative '../workbench/media_item'
require_relative '../workbench/chat_output'
require_relative '../utils/audio_probe'

module MonadicSharedTools
  module Media
    module Tools
      include VideoAnalyzeAgent

      # item: the id of a video or audio item of the work screen, as the
      # observation names it; nothing else names a file here. question: what
      # to look for (video). detailed: the user asked for a detailed analysis.
      # start, end: the part of the file to analyse (Media.part).
      def analyze_media(item: nil, question: nil, detailed: false, start: nil, end: nil, session: nil, workbench: nil)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        provider = Monadic::Utils::ProviderCapabilities.normalize(settings['provider'] || settings[:provider])
        return Media::NOT_HERE unless Monadic::Utils::ProviderCapabilities.supports?(:video, provider)

        part = begin
          Media.part(start, binding.local_variable_get(:end))
        rescue Media::BadPart => e
          return "Error: #{e.message}."
        end

        found = begin
          Monadic::Workbench::MediaItem.found(workbench, item.to_s.strip, kinds: %w[video audio], placed_by_user: true)
        rescue Monadic::Workbench::MediaItem::Refused => e
          return "Error: #{e.message}"
        end
        kind = found[:kind]
        if kind == 'audio' && !Monadic::Utils::ProviderCapabilities.supports?(:audio, provider)
          return "Error: #{Media.label(provider)} has no speech-to-text, so an audio file cannot be analysed in this chat."
        end

        resolution = Monadic::Utils::ProviderCapabilities.resolve(kind.to_sym, provider)
        return resolution[:error] if resolution[:error]

        detailed = kind == 'video' && [true, 'true'].include?(detailed)
        run = MediaRun.new(self, found.merge(item_id: item.to_s.strip), provider, workbench, session,
                           detailed: detailed, part: part)
        answer = run.answer(question.to_s.strip.empty? ? nil : question.to_s.strip)
        Media.log(provider: provider, model: run.models.compact.join('+'), kind: kind, outcome: run.outcome,
                  started: started, reused: run.reused)
        answer
      end
    end

    # One call of analyze_media on an item (found by MediaItem.found): the
    # run folder it uses or reuses, and the text the model is given.
    class MediaRun
      attr_reader :outcome, :reused

      def initialize(app, found, provider, workbench, session, detailed:, part: nil)
        @app = app
        @part = part
        @found = found
        @provider = provider
        @workbench = workbench
        @session = session
        @detailed = detailed
        @chat_id = workbench.chat_id
        @outcome = 'failed'
        @reused = false
      end

      def video?
        @found[:kind] == 'video'
      end

      def vision_model
        video? ? ImageAnalysisAgent.vision_model_for(@provider) : nil
      end

      # The model that transcribes speech, or nil (Claude).
      def stt_model
        return nil unless Monadic::Utils::ProviderCapabilities.supports?(:audio, @provider)

        @app.send(:segment_transcription_model, @provider, @session)
      end

      def models
        [vision_model, stt_model]
      end

      # What the run folder's record must match to be used again: the same
      # chat, file, provider and models, for a video the same depth, and the
      # same part (a run of the whole has none).
      def key
        same = { 'chat_id' => @chat_id, 'sha256' => @found[:sha256], 'kind' => @found[:kind], 'provider' => @provider,
                 'vision_model' => vision_model, 'stt_model' => stt_model, 'detailed' => @detailed }
        @part ? same.merge('start' => @part[0], 'end' => @part[1]) : same
      end

      def answer(question)
        earlier = reusable
        if earlier
          @reused = true
          @job = earlier[:job]
          @record = earlier[:record]
        else
          app_name = (@session.dig(:parameters, 'app_name') if @session.respond_to?(:dig)) || @app.class.name
          @job = Monadic::Workbench::ChatOutput.run_folder(session: @session, workbench: @workbench, app_name: app_name)
          return "Error: this chat has no folder to keep the analysis in." unless @job

          made = video? ? run_video : run_audio
          return made if made.is_a?(String)

          @record = key.merge(made)
        end
        answer = video? ? video_answer(question) : audio_answer
        placed = place_on_desk
        placed ? "#{answer}\n#{placed}" : answer
      rescue Monadic::Utils::VideoProbe::Rejected, Monadic::Utils::AudioProbe::Rejected => e
        "Error: #{e.message}"
      rescue Media::BadPart => e
        "Error: #{e.message}."
      rescue Monadic::Shell::TimedOut
        "Error: preparing the file took longer than #{VideoAnalyzeAgent::VIDEO_EXTRACT_TIMEOUT / 60} minutes."
      end

      private

      # The run of an earlier call that this one can use: a run folder of
      # this chat's own folder whose record matches key. None in another
      # chat's folder is ever read.
      def reusable
        folder = Monadic::Workspace::Folders.lookup({ Monadic::Workspace::Chats::SESSION_KEY => @chat_id })
        return nil unless folder && folder[:status] == :ready

        artifacts = File.join(folder[:relative_dir], 'artifacts')
        local = Monadic::Workspace::Folders.real_path(artifacts, :directory)
        return nil unless local

        Dir.children(local).grep(/\Aj_[a-z0-9]{16}\z/).sort.reverse_each do |job_id|
          relative = File.join(artifacts, job_id)
          record = read_record(relative)
          next unless record && record.slice(*key.keys) == key

          path = Monadic::Workspace::Folders.real_path(relative, :directory)
          return { job: { job_id: job_id, path: path, relative: relative }, record: record } if path
        end
        nil
      rescue SystemCallError, Monadic::Workspace::Ledger::Unreadable
        nil
      end

      def read_record(relative)
        path = Monadic::Workspace::Folders.real_path(File.join(relative, Media::RECORD))
        path ? JSON.parse(Monadic::Utils::SharedPathGuard.read_bytes!(path)) : nil
      rescue JSON::ParserError, SystemCallError, Monadic::Utils::SharedPathGuard::InvalidPath
        nil
      end

      # Kept only for a run whose every part ended well, so that a failed
      # or stopped one is made again.
      def keep_record
        return unless @complete

        Monadic::Utils::SharedPathGuard.write_file!(File.join(@job[:path], Media::RECORD), JSON.pretty_generate(@record))
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError, IOError
        nil
      end

      def input_path
        source = @found[:record] ? @found[:record][:path] : @found[:path]
        Monadic::Utils::SharedPathGuard.command_path(source.to_s, container: 'python')
      end

      def output_path
        Monadic::Utils::SharedPathGuard.command_path(@job[:path], container: 'python', must_exist: false)
      end

      # The frames and the audio of the video in the run folder, and its
      # speech: { 'frames_json', 'speech', 'stt' }, or an error.
      def run_video
        input = input_path
        output = output_path
        return 'Error: the file or its run folder is outside the shared folder.' unless input && output

        Media.check_part!(@part, Monadic::Utils::VideoProbe.check!(input)[:duration])
        frame_limit = VideoAnalyzeAgent::PROVIDER_FRAME_LIMITS.fetch(@provider)
        _stdout, stderr, status = @app.send(:run_extractor, input, output, 1, frame_limit, @detailed, part: @part)
        if stderr.to_s.include?('unrecognized arguments')
          return "Error: #{@part ? VideoAnalyzeAgent::OLD_PYTHON_PART : VideoAnalyzeAgent::OLD_PYTHON_IMAGE}"
        end

        json = Monadic::Workspace::Jobs.outputs(@job, /\Aframes_[0-9_]+\.json\z/).first
        return 'Error: the frames could not be taken from the video.' unless status.success? && json

        @extracted = { json: json, audio: Monadic::Workspace::Jobs.outputs(@job, /\Aaudio_[0-9_]+\.mp3\z/).first,
                       job: @job, input: input, output: output, chat_id: @chat_id, part: @part }
        @frames = @app.send(:read_frames_json, json)
        return "Error: #{@frames.delete_prefix('ERROR: ')}" if @frames.is_a?(String)

        { 'frames_json' => File.basename(json), 'descriptions' => {} }
      end

      # The timed transcript of the audio file in the run folder: { 'speech' }
      # or an error.
      def run_audio
        input = input_path
        output = output_path
        return 'Error: the file or its run folder is outside the shared folder.' unless input && output

        Media.check_part!(@part, Monadic::Utils::AudioProbe.check!(input)[:duration])
        speech = timed_audio(input, output)
        # A part is transcribed only with times: never the whole file instead.
        if @part && (speech.nil? || speech[:old_image])
          return "Error: #{speech ? VideoAnalyzeAgent::OLD_PYTHON_PART : "#{Media::UNTIMED_PART}."}"
        end

        speech = whole_audio if speech.nil? || speech[:old_image]
        @complete = !speech[:failed]
        { 'speech' => speech[:text] }
      end

      def timed_audio(input, output)
        model = stt_model
        return nil unless model

        chat = @chat_id
        session = @session
        result = @app.run_timed_audio(provider: @provider, model: model, input: input, job: @job, output: output,
                                      language: AudioTranscriptionAgent.chat_language(@session), part: @part,
                                      cancelled: -> { session[Monadic::Workspace::Chats::SESSION_KEY] != chat })
        return { old_image: true } if result[:fallback]

        { text: result[:text].to_s, failed: !complete_transcript?(result) }
      end

      # The whole file at once, when the Python container predates timed
      # transcripts.
      def whole_audio
        source = @found[:record] ? @found[:record][:path] : @found[:path]
        ext = File.extname(source.to_s).downcase
        unless Monadic::Utils::SharedPathGuard::AUDIO_EXTENSIONS.include?(ext)
          return { text: "Not transcribed: #{ext} files are transcribed only with times, and the Python container " \
                         'predates them (Actions > Build Python Container).', failed: true }
        end

        text = @app.audio_transcription_agent(audio_path: source, model: stt_model,
                                              lang_code: AudioTranscriptionAgent.chat_language(@session)).to_s
        failed = text.start_with?('ERROR:', 'Error:')
        { text: failed ? "Transcription failed: #{text.sub(/\A(ERROR|Error):\s*/, '')}" :
                         "#{text}\n#{AudioTranscriptionAgent::TIMED_AUDIO_UNTIMED_NOTE}", failed: failed }
      end

      def complete_transcript?(result)
        return false if result[:text].to_s.start_with?('Audio transcription failed')

        document = result[:document]
        document.nil? || document['status'] == 'complete'
      end

      # The video's speech, while its frames are described.
      def video_speech
        unless Monadic::Utils::ProviderCapabilities.supports?(:audio, @provider)
          return { text: "(Not transcribed: #{Media.label(@provider)} has no speech-to-text.)" }
        end

        speech = @app.send(:video_speech, @extracted, @provider, @session)
        return { text: '(The video has no audio track.)' } unless speech
        return { text: '(Not transcribed: the chat moved on.)', failed: true } if speech[:moved_on]

        failed = speech[:failed] || (speech[:document] && speech[:document]['status'] != 'complete')
        { text: speech[:text].to_s, failed: failed }
      end

      def video_answer(question)
        question_key = Digest::SHA256.hexdigest(question || Media::DEFAULT_QUESTION)
        descriptions = (@record['descriptions'] ||= {})
        description = descriptions[question_key]
        unless description
          @frames ||= begin
            json = Monadic::Workspace::Folders.real_path(File.join(@job[:relative], @record['frames_json'].to_s))
            json ? @app.send(:read_frames_json, json) : 'ERROR: the frames of the earlier run are gone'
          end
          return "Error: #{@frames.delete_prefix('ERROR: ')}" if @frames.is_a?(String)

          query = question || Media::DEFAULT_QUESTION
          if @record.key?('speech')
            description = describe(query)
          else
            description, speech = describe_with_speech(query)
            @record['speech'] = speech[:text]
            @speech_failed = speech[:failed]
          end
          failed = description.to_s.start_with?('ERROR:', 'Error:')
          descriptions[question_key] = description unless failed
          @complete = !failed && !@speech_failed
          keep_record
        end
        @outcome = description.to_s.start_with?('ERROR:', 'Error:') ? 'failed' : 'ok'
        compose_video(description)
      end

      def describe(query)
        if @frames.is_a?(Hash) && @frames['windows']
          @app.send(:describe_by_window, query, @frames)
        else
          @app.send(:video_vision_query, query, @frames)
        end
      rescue StandardError => e
        "ERROR: #{e.class.name.split('::').last}"
      end

      # The frames described while the speech is transcribed.
      def describe_with_speech(query)
        speech = nil
        description, = @app.send(:describe_and_transcribe, query, @frames, @extracted, @provider, @session) do
          speech = video_speech
          ''
        end
        [description, speech || { text: '(Not transcribed.)', failed: true }]
      end

      def audio_answer
        @outcome = @complete || @reused ? 'ok' : 'failed'
        keep_record unless @reused
        speech = Media.cut(@record['speech'].to_s, "#{@job[:relative]}/transcript.json")
        ["Media: #{@found[:name]} (audio#{part_note}) — item #{item_id}",
         "Speech (#{Media.label(@provider)} #{stt_model}; each line starts with the time in the recording of the " \
         'speech it holds):',
         speech,
         kept_line].join("\n")
      end

      def compose_video(description)
        frames = @frames.is_a?(Hash) ? @frames : nil
        frames ||= begin
          json = Monadic::Workspace::Folders.real_path(File.join(@job[:relative], @record['frames_json'].to_s))
          json ? @app.send(:read_frames_json, json) : nil
        end
        about = frames.is_a?(Hash) ? picture_span(frames) : ''
        duration = frames.is_a?(Hash) ? ", #{@app.send(:video_clock, (frames['duration_ms'] / 1000.0).round)}" : ''
        picture = if description.to_s.start_with?('ERROR:', 'Error:')
                    "Not described: #{description.to_s.sub(/\A(ERROR|Error):\s*/, '')}"
                  else
                    description
                  end
        stt = stt_model ? "#{Media.label(@provider)} #{stt_model}" : Media.label(@provider)
        speech = Media.cut(@record['speech'].to_s, "#{@job[:relative]}/transcript.json")
        ["Media: #{@found[:name]} (video#{duration}#{part_note}) — item #{item_id}",
         "Picture (#{Media.label(@provider)} #{vision_model}#{about}; the frames are excerpts: keep their times, " \
         'and add nothing between them):',
         picture,
         "Speech (#{stt}; times are the video's clock, keep each line's span as it is):",
         speech,
         kept_line].join("\n")
      end

      def picture_span(frames)
        list = Array(frames['frames'])
        return '' if list.empty?

        first = @app.send(:video_timestamp, list.first['timestamp_ms'])
        last = @app.send(:video_timestamp, list.last['timestamp_ms'])
        parts = frames['windows'] ? ", #{Array(frames['windows']).size} parts" : ''
        ", #{list.size} #{list.size == 1 ? 'frame' : 'frames'} #{first}–#{last}#{parts}"
      end

      def kept_line
        kept = video? ? 'the frames, the transcript and the subtitles' : 'the transcript and the subtitles'
        "Kept: #{kept} of this run are in this chat's folder (#{@job[:relative]}/)."
      end

      def item_id
        @found[:item_id]
      end

      # The part analysed, as the header says it, or nothing for the whole.
      def part_note
        return '' unless @part

        start, finish = @part
        finish ? "; part #{Media.clock(start)}–#{Media.clock(finish.ceil)}" : "; part from #{Media.clock(start)}"
      end

      # The run's timed transcript as a Markdown file of its run folder, shown
      # on the work screen as the AI's, and for a video the run's subtitles on
      # its player. What the result says of the transcript, or nil when the
      # run has no timed transcript.
      def place_on_desk
        attach_subtitles if video?
        lines = @record['speech'].to_s.lines.map(&:strip).reject(&:empty?)
        return nil unless lines.any? { |line| line.match?(TIMED_LINE) }

        name = "#{transcript_stem} transcript.md"
        path = File.join(@job[:relative], name)
        unless Monadic::Workspace::Folders.real_path(path)
          Monadic::Workbench::ChatOutput.keep(@job, name, transcript_markdown(lines))
        end
        if Monadic::Workbench::ChatOutput.show(path, @workbench)
          "On the work screen: the transcript with its times is shown in the Files tab (#{path})."
        else
          "The transcript with its times was saved as #{path}, but the work screen could not show it."
        end
      rescue Monadic::Utils::SharedPathGuard::InvalidPath, SystemCallError
        nil
      end

      # A line of a timed transcript ("[00:01–00:05] ...").
      TIMED_LINE = /\A\[\d+:\d{2}(?::\d{2})?–\d+:\d{2}(?::\d{2})?\]/

      # The file's name without its extension, as a name of the shared
      # folder takes it.
      def transcript_stem
        stem = File.basename(@found[:name].to_s, '.*').gsub(/[^\p{L}\p{N} ._-]/, '_').strip[0, 80].to_s
        stem.empty? || stem.start_with?('.') ? 'media' : stem
      end

      def transcript_markdown(lines)
        title = "# Transcript of #{@found[:name].to_s.gsub(/[\r\n]/, ' ')}"
        about = @part ? "Part #{part_note.delete_prefix('; part ')}. " : ''
        note = "#{about}Each line starts with the time in the file of the speech it holds."
        "#{([title, note] + lines).join("\n\n")}\n"
      end

      # The subtitles (WebVTT) the run kept in its run folder, on the video's
      # player of the work screen.
      def attach_subtitles
        path = File.join(@job[:relative], 'transcript.vtt')
        return unless Monadic::Workspace::Folders.real_path(path)

        board = Monadic::Workbench::Board.existing(@chat_id) or return
        return unless board.attach_subtitles(item_id, sha256: @found[:sha256], path: path)

        Monadic::Workbench::Channel.changed(@chat_id)
      end
    end
  end
end
