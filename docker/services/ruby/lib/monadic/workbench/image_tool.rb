# frozen_string_literal: true

require 'base64'
require 'json'
require 'securerandom'
require_relative 'board'
require_relative 'board_edit'
require_relative 'edit_inputs'
require_relative 'sent'
require_relative 'image_check'
require_relative 'caller'
require_relative 'job_output'
require_relative 'offer'
require_relative '../utils/environment'
require_relative '../utils/shared_path_guard'
require_relative '../utils/tool_image_utils'

module Monadic
  module Workbench
    # What the image tools of a chat (each provider's) share, apart from
    # calling their provider: whether a tool may run for the chat, which
    # image an edit starts from, and a run of a generator whose image goes
    # to the chat's workbench. Calls no provider API.
    module ImageTool
      # The edit's images: the bytes of an image (board_input), or the original and the drawn
      # reference of a whiteboard drawn on an image (inputs, in that order:
      # BoardEdit::Input); others: further images of the work screen that go
      # with it (BoardEdit::Input).
      Source = Struct.new(:board_input, :inputs, :others, keyword_init: true) do
        def drawn? = !inputs.nil?
      end

      # Said to the image model before the user's words when an edit is
      # given the original and the drawn reference.
      DRAWN_NOTE = 'Edit the first image. The second image is the same picture with marks the user drew on it, ' \
                   'showing what to change and where; leave the marks themselves out of the result. '

      PENDING = 'The whiteboard is being made an image (a turn left it): try again once it is one; nothing is edited.'

      # An edit that cannot start: the message says why.
      class NoSource < StandardError; end

      module_function

      # Why a tool may not run for this reply, or nil. Nothing is made
      # without the chat to put it in (never saved elsewhere).
      def refusal(workbench)
        return '❌ Image generation failed: the chat this reply is for could not be identified.' unless workbench

        nil
      end

      # The item of the work screen item_id names (by its id, or by its file's
      # name or path: Board#item_named): an image (read at the
      # version it has now, selected or not), or a whiteboard drawn on an
      # image (its picture and the board as the tab draws it: only one the
      # tab shows). Nothing else, and no other image in its place.
      def item_source(workbench, item_id)
        board = workbench && Board.existing(workbench.chat_id)
        item = board&.item_named(item_id) or raise NoSource, '❌ That item is not on the work screen now: nothing is edited.'
        raise NoSource, "❌ #{Board::PUT_AWAY.sub(/\A./, &:upcase)}: nothing is edited." if item['place'] == 'stash'
        # A whiteboard that left Now is made an image by a page first: nothing
        # is edited in its place meanwhile.
        raise NoSource, "❌ #{PENDING}" if board.image_pending(item['id'])
        return drawn_source(workbench, item['id']) if BoardEdit.whiteboard?(item)
        unless item['artifact'] || item.dig('file', 'preview') == 'image'
          raise NoSource, '❌ That item is not an image or a whiteboard drawn on one: nothing is edited.'
        end

        drawn_image_source(workbench, board, item) || Source.new(board_input: input_of(board, item))
      rescue Board::Refused, Artifact::Missing, Artifact::Changed, Artifact::NotAllowed, FileItem::Busy => e
        raise NoSource, "❌ That item cannot be edited (#{e.message}): no other image is used in its place."
      end

      # item_source for item_ids: the first is the image to edit, the others
      # go with it as they are, at most `limit` images in all.
      def items_source(workbench, item_ids, limit:)
        first, *more = item_ids.uniq
        source = item_source(workbench, first)
        return source if more.empty?

        count = (source.drawn? ? source.inputs.size : 1) + more.size
        raise NoSource, "❌ At most #{limit} images go with one edit: nothing is edited." if count > limit

        source.others = more.map do |id|
          image = item_image(workbench, id)
          BoardEdit::Input.new(role: 'original', bytes: image[:bytes], content_type: image[:content_type])
        end
        source
      end

      # The image of the work screen's item item_id, for a tool that starts
      # from one (a video's first frame, music made from it): read at the
      # version it has now, { content_type:, bytes: }. An item that is no
      # image is refused, with no other image in its place.
      def item_image(workbench, item_id)
        board = workbench && Board.existing(workbench.chat_id)
        item = board&.item_named(item_id) or raise NoSource, '❌ That item is not on the work screen now: nothing is made from it.'
        raise NoSource, "❌ #{Board::PUT_AWAY.sub(/\A./, &:upcase)}: nothing is made from it." if item['place'] == 'stash'
        unless item['artifact'] || item.dig('file', 'preview') == 'image'
          raise NoSource, '❌ That item is not an image: nothing is made from it.'
        end

        input_of(board, item)
      rescue Board::Refused, Artifact::Missing, Artifact::Changed, Artifact::NotAllowed, FileItem::Busy => e
        raise NoSource, "❌ That image cannot be read (#{e.message}): no other image is used in its place."
      end

      # The picture and the drawn reference of the whiteboard item_id.
      def drawn_source(workbench, item_id)
        Source.new(inputs: BoardEdit.inputs(workbench, item_id: item_id))
      rescue BoardEdit::NoSource => e
        raise NoSource, "❌ #{e.message.sub(/\A./, &:upcase)}: nothing is edited."
      end

      # An image the user drew on: the image and the drawn reference
      # (BoardEdit.image_inputs), or nil for an image with no drawing.
      def drawn_image_source(workbench, board, item)
        drawing = board.drawing_on(item['id']) or return nil

        Source.new(inputs: BoardEdit.image_inputs(workbench, board, item, drawing, input_of(board, item)))
      rescue BoardEdit::NoSource => e
        raise NoSource, "❌ #{e.message.sub(/\A./, &:upcase)}: nothing is edited."
      end

      # An image item's bytes, read now and checked.
      def input_of(board, item)
        return board.image_input(item['id']) if item['artifact']

        read = board.file_read(item['id'], sha256: item.dig('file', 'sha256'))
        image_input(read[:bytes], item.dig('file', 'path')).merge(id: item['id'], name: item.dig('file', 'name'))
      end

      # The prompt sent with the edit: for the original and its drawn
      # reference, what each is comes first.
      def edit_prompt(source, prompt)
        source&.drawn? ? DRAWN_NOTE + prompt.to_s : prompt
      end

      # Runs a generator for the reply's chat in a job folder of its own,
      # places the image it made in the chat's folder and puts it on the
      # workbench (Offer): the block gets the
      # job's out/ folder and the paths of its inputs (the board image an
      # edit starts from, given through in/), and returns what the generator
      # said. Returns the Offered image, or what the generator said when it
      # made none. The job folder is removed in every case.
      def run_job(workbench, board_input: nil, drawn: nil, others: nil)
        sending = work_screen_inputs(board_input, Array(drawn) + Array(others))
        begin
          Sent.check_room!(workbench.chat_id, sending.sum { |input| input[:bytes].bytesize })
        rescue Sent::Full => e
          return "❌ Image generation failed: #{e.message}."
        end
        job = JobOutput.make(workbench.chat_id)
        begin
          inputs = []
          if board_input
            ext = board_input[:content_type].split('/').last.sub('jpeg', 'jpg')
            inputs << JobOutput.put_input!(job, "input.#{ext}", board_input[:bytes])
          end
          # The original first, then the drawn reference, then the others.
          (Array(drawn) + Array(others)).each_with_index do |input, i|
            ext = input.content_type.split('/').last.sub('jpeg', 'jpg')
            inputs << JobOutput.put_input!(job, "input-#{i + 1}-#{input.role}.#{ext}", input.bytes)
          end
          said = yield JobOutput.out_dir(job), inputs
          keep_sent(workbench, sending, said)
          return said if JobOutput.files(job).empty?

          # An edit of a generated image keeps where it came from; one of a
          # file of the shared folder does not (as with a named file).
          derived_from = board_input&.dig(:artifact_id) && { artifact_id: board_input[:artifact_id], sha256: board_input[:sha256] }
          Offer.image(workbench, job, derived_from: derived_from).tap { |offered| offered.notice = notice_in(said) }
        rescue Board::PlacedOnly => e
          # Not a failed generation: the image is in the shared folder.
          "The image was saved in the shared folder as `#{e.path}`, but it is not shown in the work screen: #{e.message}"
        rescue Board::Refused, ImageCheck::Refused, JobOutput::Refused => e
          "❌ Image generation failed: #{e.message}"
        ensure
          begin
            JobOutput.remove(job)
          rescue StandardError => e
            # Left for later; what the run gave is what is answered.
            Monadic::Utils::ExtraLogger.log { "[Workbench] Job folder not removed: #{e.class}: #{e.message}" }
          end
        end
      end

      # The images of the work screen an edit sends (a board image, or a
      # whiteboard's picture and the reference drawn on it), with their roles.
      def work_screen_inputs(board_input, drawn)
        out = []
        out << { role: 'original', bytes: board_input[:bytes], content_type: board_input[:content_type] } if board_input
        Array(drawn).each { |input| out << { role: input.role, bytes: input.bytes, content_type: input.content_type } }
        out
      end

      # When the generator handed its request to the provider (said:
      # its JSON says posted), the images of the work screen it sent are
      # kept as sent and recorded for the reply's message (EditInputs),
      # taken or refused as the generator says; otherwise nothing is.
      def keep_sent(workbench, sending, said)
        return if sending.empty?

        result = JSON.parse(said.to_s[/\{.*\}/m].to_s)
        return unless result.is_a?(Hash) && result['posted'] == true

        state = result['success'] == true ? 'sent' : 'refused'
        call = "e_#{SecureRandom.hex(8)}"
        app_name = workbench.session.respond_to?(:[]) ? workbench.session[:parameters]&.dig('app_name') : nil
        sending.each do |input|
          sha256 = Sent.keep!(workbench.chat_id, input[:bytes], input[:content_type], app_name: app_name)
          recorded = EditInputs.add(workbench.request_id, workbench.chat_id, call: call, role: input[:role],
                                                                             sha256: sha256,
                                                                             content_type: input[:content_type], state: state,
                                                                             session: workbench.session)
          Sent.done(workbench.chat_id, [sha256]) unless recorded
        rescue Sent::Refused
          next
        end
      rescue JSON::ParserError
        nil
      end

      # An input the server gave a run (JobOutput.put_input!), for a provider
      # that sends the bytes itself.
      def job_input(path)
        image_input(JobOutput.read_input(path), File.basename(path))
      end

      def image_input(bytes, name)
        type = bytes && Monadic::Utils::ToolImageUtils.image_media_type(bytes)
        raise NoSource, "❌ Not an image that can be sent: #{name}" unless type.to_s.start_with?('image/')

        { content_type: type, bytes: bytes }
      end

      # The longest notice a reply line takes.
      NOTICE_LIMIT = 300

      # What a generator's JSON said the user should know beside the image:
      # its message when it used another model than the one asked for. Only
      # a fixed text of our own generator scripts is meant here, never an
      # error of the provider or a model's output.
      def notice_in(said)
        result = JSON.parse(said.to_s[/\{.*\}/m].to_s)
        notice = result.is_a?(Hash) && result['fallback_from'] ? result['message'] : nil
        notice.is_a?(String) && !notice.strip.empty? ? notice.strip[0, NOTICE_LIMIT] : nil
      rescue JSON::ParserError
        nil
      end
    end
  end
end
