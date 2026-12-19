import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

// Screen 3: Actions, plus the About view it opens.
module ActionsMenu {
    const SENS_NAMES = ["Low", "Medium", "High"] as Array<String>;

    function open(roomId as String) as Void {
        var room = Store.getRoom(roomId);
        var menu = new WatchUi.Menu2({ :title => room != null ? room["n"] as String : "Actions" });
        var on = room != null && room["on"] == true;
        menu.addItem(new WatchUi.MenuItem(on ? "Turn off" : "Turn on",
            room != null ? MenuUtil.stateLabel(room) : null, :toggle, null));

        var scenes = Store.getScenes(roomId);
        menu.addItem(new WatchUi.MenuItem("Scenes",
            scenes != null ? scenes.size().toString() : null, :scenes, null));

        if (room != null && room["ct"] == true) {
            menu.addItem(new WatchUi.MenuItem("Warmth", null, :warmth, null));
        }
        menu.addItem(new WatchUi.MenuItem("Switch room", room != null ? room["n"] as String : null, :room, null));
        menu.addItem(new WatchUi.MenuItem("Sensitivity", SENS_NAMES[Store.getSens()], :sens, null));
        menu.addItem(new WatchUi.MenuItem("Calibrate wrist", Store.isCalibrated() ? "Done" : "Not set", :calibrate, null));
        menu.addItem(new WatchUi.MenuItem("About", appVersion(), :about, null));
        WatchUi.pushView(menu, new ActionsDelegate(roomId), WatchUi.SLIDE_UP);
    }

    function appVersion() as String {
        return WatchUi.loadResource(Rez.Strings.AppVersion) as String;
    }
}

class ActionsDelegate extends WatchUi.Menu2InputDelegate {
    private var _roomId as String;
    private var _toggledOn as Boolean = false;

    function initialize(roomId as String) {
        Menu2InputDelegate.initialize();
        _roomId = roomId;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :toggle) {
            toggleRoom();
        } else if (id == :scenes) {
            ScenesMenu.open(_roomId);
        } else if (id == :warmth) {
            WarmthMenu.open(_roomId);
        } else if (id == :room) {
            Nav.openRoomPicker();
        } else if (id == :sens) {
            var next = (Store.getSens() + 1) % 3;
            Store.setSens(next);
            item.setSubLabel(ActionsMenu.SENS_NAMES[next]);
            WatchUi.requestUpdate();
        } else if (id == :calibrate) {
            Nav.openCalibration();
        } else if (id == :about) {
            var view = new MessageView(aboutText("checking..."));
            WatchUi.pushView(view, new MessageDelegate(), WatchUi.SLIDE_UP);
            hueClient().health(new AboutLoader(view).method(:onHealth));
        }
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
    }

    // Optimistic: update the cache, toast, return to Dimmer, then send. A
    // failure reverts the cache and shows the reason.
    private function toggleRoom() as Void {
        if (hueClient().isStateBusy()) {
            Nav.toast(Err.message(Err.BUSY));
            return;
        }
        var room = Store.getRoom(_roomId);
        var wasOn = room != null && room["on"] == true;
        _toggledOn = wasOn ? false : true;
        Store.updateRoom(_roomId, _toggledOn, null);
        hueClient().setState(_roomId, { "on" => _toggledOn }, method(:onToggled));
        Nav.toast(_toggledOn ? "Lights on" : "Lights off");
        Nav.popToDimmer(1);
    }

    function onToggled(result as Dictionary or Null, err as Number) as Void {
        if (err == Err.OK) {
            return;
        }
        Store.updateRoom(_roomId, _toggledOn ? false : true, null);
        if (!Nav.handleError(err, _roomId, 0)) {
            Nav.toast(Err.message(err));
            WatchUi.requestUpdate();
        }
    }

    static function aboutText(health as String) as String {
        var last = Store.getLastErr();
        return "Lumos " + ActionsMenu.appVersion() + "\nRelay: " + health
            + "\nLast code: " + (last != null ? last.toString() : "none");
    }
}

// Fills the About view once /v1/health answers.
class AboutLoader {
    private var _view as MessageView;

    function initialize(view as MessageView) {
        _view = view;
    }

    function onHealth(result as Dictionary or Null, err as Number) as Void {
        var text;
        if (err != Err.OK || result == null) {
            text = Err.message(err);
        } else if (result["linked"] == true) {
            text = "ok, linked";
        } else {
            text = "ok, Hue not linked";
        }
        _view.setText(ActionsDelegate.aboutText(text));
    }
}
