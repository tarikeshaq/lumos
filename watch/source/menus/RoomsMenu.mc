import Toybox.Lang;
import Toybox.WatchUi;

// Screen 1: Rooms. Cache-first; a refresh on open updates sublabels in place.
module RoomsMenu {
    // Last-used room first, then alphabetical (case-insensitive).
    function sorted(rooms as Array<Dictionary>, lastId as String or Null) as Array<Dictionary> {
        var byName = MenuUtil.sortByName(rooms);
        if (lastId == null) {
            return byName;
        }
        var out = [] as Array<Dictionary>;
        for (var i = 0; i < byName.size(); i++) {
            if (lastId.equals(byName[i]["id"] as String)) {
                out.add(byName[i]);
            }
        }
        for (var i = 0; i < byName.size(); i++) {
            if (!lastId.equals(byName[i]["id"] as String)) {
                out.add(byName[i]);
            }
        }
        return out;
    }

    // First view at launch when there is no usable last room.
    function initialView() as [WatchUi.Views, WatchUi.InputDelegates] {
        var rooms = Store.getRooms();
        if (rooms == null) {
            var loader = new RoomsLoader();
            loader.start();
            return [new WatchUi.ProgressBar("Loading rooms", null), loader];
        }
        var menu = new RoomsListMenu(rooms, Store.getLastRoom());
        var delegate = new RoomsDelegate(menu, false);
        delegate.refresh();
        return [menu, delegate];
    }

    function open(replace as Boolean, switching as Boolean) as Void {
        var rooms = Store.getRooms();
        if (rooms == null) {
            var loader = new RoomsLoader();
            Nav.show(new WatchUi.ProgressBar("Loading rooms", null), loader, replace);
            loader.start();
            return;
        }
        var menu = new RoomsListMenu(rooms, Store.getLastRoom());
        var delegate = new RoomsDelegate(menu, switching);
        Nav.show(menu, delegate, replace);
        delegate.refresh();
    }
}

class RoomsListMenu extends ListMenu {
    private var _ids as Array<String> = [];

    function initialize(rooms as Array<Dictionary>, lastId as String or Null) {
        ListMenu.initialize("Rooms");
        populate(RoomsMenu.sorted(rooms, lastId));
    }

    // Applies fresh data: in place when the rooms are unchanged, else rebuilt.
    function sync(rooms as Array<Dictionary>, lastId as String or Null) as Void {
        var list = RoomsMenu.sorted(rooms, lastId);
        var same = list.size() == _ids.size() && list.size() > 0;
        for (var i = 0; same && i < list.size(); i++) {
            same = _ids[i].equals(list[i]["id"] as String);
        }
        if (!same) {
            clearAll();
            populate(list);
        } else {
            for (var i = 0; i < list.size(); i++) {
                var item = getItem(i);
                if (item != null) {
                    item.setLabel(list[i]["n"] as String);
                    item.setSubLabel(MenuUtil.stateLabel(list[i]));
                    updateItem(item, i);
                }
            }
        }
        WatchUi.requestUpdate();
    }

    private function populate(list as Array<Dictionary>) as Void {
        _ids = [];
        if (list.size() == 0) {
            // Not selectable: the delegate ignores the :none id.
            add(new WatchUi.MenuItem("No rooms found", "Check the Hue app", :none, null));
            return;
        }
        for (var i = 0; i < list.size(); i++) {
            var id = list[i]["id"] as String;
            _ids.add(id);
            add(new WatchUi.MenuItem(list[i]["n"] as String, MenuUtil.stateLabel(list[i]), id, null));
        }
    }
}

class RoomsDelegate extends WatchUi.Menu2InputDelegate {
    private var _menu as RoomsListMenu;
    private var _switching as Boolean;

    function initialize(menu as RoomsListMenu, switching as Boolean) {
        Menu2InputDelegate.initialize();
        _menu = menu;
        _switching = switching;
    }

    function refresh() as Void {
        hueClient().getRooms(method(:onRooms));
    }

    function onRooms(result as Dictionary or Null, err as Number) as Void {
        if (err == Err.OK && result != null && result["rooms"] instanceof Array) {
            var rooms = result["rooms"] as Array<Dictionary>;
            Store.setRooms(rooms);
            _menu.sync(rooms, Store.getLastRoom());
        } else if (err != Err.BUSY) {
            // Keep showing the cache; only fatal errors replace the screen.
            if (Err.isFatal(err)) {
                Nav.handleError(err, null, 0);
            }
        }
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id instanceof String) {
            Nav.roomChosen(id, _switching);
        }
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
    }
}

// First run, no cache: "Loading rooms" until the list arrives.
class RoomsLoader extends WatchUi.BehaviorDelegate {
    function initialize() {
        BehaviorDelegate.initialize();
    }

    function start() as Void {
        hueClient().getRooms(method(:onRooms));
    }

    function onRooms(result as Dictionary or Null, err as Number) as Void {
        if (err == Err.OK && result != null && result["rooms"] instanceof Array) {
            var rooms = result["rooms"] as Array<Dictionary>;
            Store.setRooms(rooms);
            var menu = new RoomsListMenu(rooms, Store.getLastRoom());
            Nav.show(menu, new RoomsDelegate(menu, false), true);
        } else if (!Nav.handleError(err, null, 0)) {
            Nav.showMessage(Err.message(err), true);
        }
    }
}
