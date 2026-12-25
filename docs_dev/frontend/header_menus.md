# Header Menus

`public/js/monadic/menu-panels.js` opens the header's menus and the **Speech Settings** panel. Both are drawn by `RowMenu` (`row-menu.js`), as the "⋯" menus of the side column are.

## The Menus

The controls behind the header's menus are in `#menu-panels` (`views/index.erb`), which is never shown: the buttons of a session, `#conversation-language`, and the theme buttons. An item of a menu presses its button or chooses its option. Scripts go on using those elements by id.

To add an item, put its button into `#menu-panels` and name it in `MENUS`.

## Long Lists

`RowMenu.open(button, items, { search: { label, none } })` puts a search field over the items. It is a field and a list box, not a menu. An item is found by its label and by its `words`, without regard to case or accents.

## Speech Settings

The button's `data-menu-panel` names the elements it shows, by id. They are moved into the panel while it is open and back to their places when it closes, so each setting is in the page once.
