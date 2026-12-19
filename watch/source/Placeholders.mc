import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

// Stand-ins for the Dimmer and calibration screens. The Dimmer step deletes
// this file and repoints Nav.openDimmer / Nav.openCalibration / Nav.initialView.

class PlaceholderDimmerView extends WatchUi.View {
    private var _roomId as String;
    private var _refreshed as Boolean = false;

    function initialize(roomId as String) {
        View.initialize();
        _roomId = roomId;
    }

    // Refresh once on first show; later shows keep the optimistic cache so a
    // stale read cannot overwrite a command still in flight.
    function onShow() as Void {
        if (_refreshed) {
            return;
        }
        _refreshed = true;
        hueClient().getRoom(_roomId, method(:onRoom));
    }

    function onRoom(result as Dictionary or Null, err as Number) as Void {
        if (err == Err.OK && result != null) {
            Store.updateRoom(_roomId, result["on"] as Boolean, result["b"] as Number);
            WatchUi.requestUpdate();
        } else {
            Nav.handleError(err, _roomId, 0);
        }
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        var cx = dc.getWidth() / 2;
        var cy = dc.getHeight() / 2;
        var room = Store.getRoom(_roomId);
        var name = room != null ? room["n"] as String : "?";
        var level = "";
        if (room != null) {
            level = room["on"] ? (room["b"] as Number).toString() + "%" : "Off";
        }
        dc.drawText(cx, cy - 50, Graphics.FONT_SMALL, name, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText(cx, cy + 10, Graphics.FONT_LARGE, level, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_BLACK);
        dc.drawText(cx, cy + 70, Graphics.FONT_XTINY, "Hold UP for menu", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class PlaceholderDimmerDelegate extends WatchUi.BehaviorDelegate {
    private var _roomId as String;

    function initialize(roomId as String) {
        BehaviorDelegate.initialize();
        _roomId = roomId;
    }

    // MENU (hold UP).
    function onMenu() as Boolean {
        Nav.openActions(_roomId);
        return true;
    }

    function onSwipe(evt as WatchUi.SwipeEvent) as Boolean {
        if (evt.getDirection() == WatchUi.SWIPE_UP) {
            Nav.openActions(_roomId);
            return true;
        }
        return false;
    }
}

class PlaceholderCalibrationView extends WatchUi.View {
    function initialize() {
        View.initialize();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        dc.drawText(dc.getWidth() / 2, dc.getHeight() / 2, Graphics.FONT_SMALL, "Calibration (todo)",
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class PlaceholderCalibrationDelegate extends WatchUi.BehaviorDelegate {
    function initialize() {
        BehaviorDelegate.initialize();
    }
}
