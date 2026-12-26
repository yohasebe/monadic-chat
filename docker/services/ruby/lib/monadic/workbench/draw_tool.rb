# frozen_string_literal: true

require_relative 'whiteboard'

module Monadic
  module Workbench
    # How draw_on_whiteboard is described to a model, the same in a chat and
    # in a live conversation (Workbench::Draw does it).
    module DrawTool
      NAME = 'draw_on_whiteboard'
      DESCRIPTION =
        'Draw on the whiteboard open in Now on the work screen beside the chat: one is open at a time, and it stays in ' \
        'Now from turn to turn. When none is open, the chat\'s whiteboard is opened again as it was left, with what ' \
        'the user and you drew on it (a new, blank one the first time); new_whiteboard does the same, and is refused ' \
        'while one is open. To start from a blank board, ask the user first: do not remove what is there on your own. ' \
        'A whiteboard kept as a turn left it is not drawn on. ' \
        'The board is 1600 wide and 1000 high; x goes right and y down ' \
        'from its top left. shapes is a JSON array of shapes, each with a type: ' \
        '"box" (a rectangle) or "ellipse" with x, y, and optionally w, h (it grows to hold its text), a text written in ' \
        'its middle (\n starts a new line), ' \
        "size (#{Whiteboard::SIZES[0..-2].join(', ')} or #{Whiteboard::SIZES.last}) " \
        'and fill ("none", "light" or "solid"); ' \
        '"arrow" or "line" with from and to, the ids of the two shapes it joins (drawn with right angles round the ' \
        'boxes in its way, and following them when they move; route "straight" for a straight one), or with x1, y1, ' \
        'x2, y2, and an optional text written by it (such as "yes" or "no"); ' \
        '"text" with x, y (its top left), text and size; "pen" with points, a list of [x, y]; ' \
        '"path" with d, an outline written as SVG path data in the board\'s coordinates (M, L, C, Q, A, Z and the ' \
        'others), a color for its line ("none" for no line) and fill_color for its inside (a color; left out: not ' \
        'filled). ' \
        'Any shape may have an id (letters, digits, - and _: give ids to shapes you join or change later), a color ' \
        '(black, red, orange, yellow, lime, green, sky, blue, violet, pink, white, silver, gray, brown, peach, olive, ' \
        'teal, navy, purple or magenta; violet when left out) and a stroke (3, 6, 12 or 24). ' \
        'A shape with the id of one on the board changes it: give only what changes (x and y to move it). remove ' \
        'takes shapes off by their ids. Look at the whiteboard first (look_at_workbench) to see what is on it, with ' \
        'the ids of its shapes. For a diagram of boxes joined by arrows, give layout "right" (columns, left to right) or ' \
        '"down" (rows, top to bottom) and leave out the boxes\' x and y: the new boxes are placed by the arrows between ' \
        'them, in a free part of the board. A new box, ellipse or text that partly covers another shape is moved to a ' \
        'free place nearby. For a picture (parts drawn over each other), build it from paths, later ones over earlier ' \
        'ones, and give layout "exact": nothing is moved. The ' \
        'result lists what was moved or grown (adjusted) and what is still wrong (issues: an overlap, an arrow through a ' \
        'box); fix an issue with another call if it matters. ' \
        'Use it to explain with a diagram, or when the user asks you to draw. Deleting your message takes off the ' \
        'shapes it added; what was there before stays.'
      SHAPES = 'A JSON array of the shapes to add or change'
      REMOVE = 'The ids of shapes to take off the whiteboard'
      NEW_BOARD = "true to open the chat's whiteboard when none is open in Now (as it was left; a new one the first time)"
      LAYOUT = '"right" or "down" to place the new boxes by their arrows; "exact" to leave every shape where it is given ' \
               '(a picture); "none" (default) to place them at their x and y'
    end
  end
end
