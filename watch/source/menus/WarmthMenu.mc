import Toybox.Lang;
import Toybox.WatchUi;

// Screen 5: Warmth. Five fixed presets.
module WarmthMenu {
    const NAMES = ["Candle", "Warm", "Neutral", "Cool", "Daylight"] as Array<String>;
    const MIREK = [455, 370, 250, 200, 153] as Array<Number>;

    function open(roomId as String) as Void {
        var menu = new WatchUi.Menu2({ :title => "Warmth" });
        for (var i = 0; i < NAMES.size(); i++) {
            menu.addItem(new WatchUi.MenuItem(NAMES[i], null, i, null));
        }
        WatchUi.pushView(menu, new WarmthDelegate(roomId), WatchUi.SLIDE_UP);
    }
}

class WarmthDelegate extends WatchUi.Menu2InputDelegate {
    private var _roomId as String;

    function initialize(roomId as String) {
        Menu2InputDelegate.initialize();
        _roomId = roomId;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var i = item.getId();
        if (!(i instanceof Number)) {
            return;
        }
        if (hueClient().isStateBusy()) {
            Nav.toast(Err.message(Err.BUSY));
            return;
        }
        hueClient().setState(_roomId, { "ct" => WarmthMenu.MIREK[i] }, method(:onSet));
        Nav.toast(WarmthMenu.NAMES[i]);
        Nav.popToDimmer(2);
    }

    function onSet(result as Dictionary or Null, err as Number) as Void {
        if (err != Err.OK && !Nav.handleError(err, _roomId, 0)) {
            Nav.toast(Err.message(err));
        }
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
    }
}
