# frozen_string_literal: true

require 'fileutils'
require 'json'

# A whiteboard drawn on a picture, as the work screen still reads them (new
# boards are plain): its file with the picture's record, the picture's copy
# beside it, the board open in Now. record: the picture's (as
# WhiteboardBackground.record_for makes it); bytes: the picture, or nil to
# keep no copy.
module BoardOnImage
  def board_on_image(chat, record, bytes: nil, origin:, epoch:, app_name: 'ChatOpenAI')
    board = Monadic::Workbench::Board.for(chat)
    folder, dir = Monadic::Workbench::Whiteboard.folder_of(chat, app_name)
    if bytes
      assets = File.join(dir, Monadic::Workbench::WhiteboardBackground::DIRNAME)
      FileUtils.mkdir_p(assets)
      File.binwrite(File.join(assets, Monadic::Workbench::WhiteboardBackground.name_of(record)), bytes)
    end
    taken = Dir.children(dir).filter_map { |f| f[Monadic::Workbench::Whiteboard::TAKEN, 1]&.to_i }
    name = "whiteboard-#{board.board_number(taken.max || 0)}"
    data = Monadic::Workbench::Whiteboard.clean({ 'shapes' => [] }, background: record)
    File.write(File.join(dir, "#{name}#{Monadic::Workbench::Whiteboard::EXTENSION}"), JSON.generate(data))
    item, = board.add_file(path: File.join(folder, Monadic::Workbench::Whiteboard::DIRNAME,
                                           "#{name}#{Monadic::Workbench::Whiteboard::EXTENSION}"),
                           origin: origin, epoch: epoch, wait: 0, open_board: true)
    item
  end

  # The same, on the image item image of the work screen (its version).
  def board_on_item(chat, image, origin:, epoch:)
    board = Monadic::Workbench::Board.for(chat)
    bytes = Monadic::Workbench::WhiteboardBackground.bytes_of(board, image['id'], image.dig('file', 'sha256'))
    board_on_image(chat, Monadic::Workbench::WhiteboardBackground.record_for(bytes), bytes: bytes, origin: origin, epoch: epoch)
  end
end
