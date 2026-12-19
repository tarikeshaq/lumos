import Toybox.Lang;
import Toybox.WatchUi;

// Screen 4: Scenes. Cached per room, refreshed on open.
module ScenesMenu {
    function open(roomId as String) as Void {
        var cached = Store.getScenes(roomId);
        var menu = new ScenesListMenu(cached != null ? cached : []);
        var delegate = new ScenesDelegate(roomId, menu);
        WatchUi.pushView(menu, delegate, WatchUi.SLIDE_UP);
        delegate.refresh();
    }
}

class ScenesListMenu extends ListMenu {
    function initialize(scenes as Array<Dictionary>) {
        ListMenu.initialize("Scenes");
        populate(scenes);
    }

    function populate(scenes as Array<Dictionary>) as Void {
        clearAll();
        var list = MenuUtil.sortByName(scenes);
        if (list.size() == 0) {
            add(new WatchUi.MenuItem("No scenes", null, :none, null));
            return;
        }
        for (var i = 0; i < list.size(); i++) {
            add(new WatchUi.MenuItem(list[i]["n"] as String, null, list[i]["id"] as String, null));
        }
    }
}

class ScenesDelegate extends WatchUi.Menu2InputDelegate {
    private var _roomId as String;
    private var _menu as ScenesListMenu;

    function initialize(roomId as String, menu as ScenesListMenu) {
        Menu2InputDelegate.initialize();
        _roomId = roomId;
        _menu = menu;
    }

    function refresh() as Void {
        hueClient().getScenes(_roomId, method(:onScenes));
    }

    function onScenes(result as Dictionary or Null, err as Number) as Void {
        if (err == Err.OK && result != null && result["scenes"] instanceof Array) {
            var scenes = result["scenes"] as Array<Dictionary>;
            Store.setScenes(_roomId, scenes);
            _menu.populate(scenes);
            WatchUi.requestUpdate();
        } else if (err != Err.BUSY && !Nav.handleError(err, _roomId, 2)) {
            Nav.toast(Err.message(err));
        }
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (!(id instanceof String)) {
            return;
        }
        if (hueClient().isStateBusy()) {
            Nav.toast(Err.message(Err.BUSY));
            return;
        }
        hueClient().recallScene(id, method(:onRecalled));
        Nav.toast("Scene set");
        Nav.popToDimmer(2);
    }

    function onRecalled(result as Dictionary or Null, err as Number) as Void {
        if (err != Err.OK && !Nav.handleError(err, null, 0)) {
            Nav.toast(Err.message(err));
        }
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
    }
}
