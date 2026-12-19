import Toybox.System;
import Toybox.Lang;
import Toybox.WatchUi;

// Maps buttons, taps and swipes to controller calls (spec "Dimmer controls").
class DimmerDelegate extends WatchUi.BehaviorDelegate {
    private var _ctl as DimmerController;
    private var _roomId as String;

    function initialize(ctl as DimmerController, roomId as String) {
        BehaviorDelegate.initialize();
        _ctl = ctl;
        _roomId = roomId;
    }

    // START.
    function onSelect() as Boolean {
        _ctl.onStart();
        return true;
    }

    // Only taps near the centre engage or lock; the rest of the screen is inert.
    function onTap(evt as WatchUi.ClickEvent) as Boolean {
        var xy = evt.getCoordinates();
        var settings = System.getDeviceSettings();
        var c = settings.screenWidth / 2.0;
        var limit = c * Config.TAP_CENTRE_FRAC;
        var dx = xy[0] - c;
        var dy = xy[1] - c;
        if (dx * dx + dy * dy <= limit * limit) {
            _ctl.onStart();
        }
        return true;
    }

    // BACK: cancel when engaged, else leave (exits the app when this is the
    // only view).
    function onBack() as Boolean {
        if (!_ctl.back()) {
            WatchUi.popView(WatchUi.SLIDE_RIGHT);
        }
        return true;
    }

    // UP press.
    function onPreviousPage() as Boolean {
        _ctl.step(Config.STEP);
        return true;
    }

    // DOWN press.
    function onNextPage() as Boolean {
        _ctl.step(-Config.STEP);
        return true;
    }

    // MENU (hold UP).
    function onMenu() as Boolean {
        openActions();
        return true;
    }

    function onSwipe(evt as WatchUi.SwipeEvent) as Boolean {
        var dir = evt.getDirection();
        if (dir == WatchUi.SWIPE_UP) {
            openActions();
            return true;
        }
        if (dir == WatchUi.SWIPE_DOWN) {
            return true;  // would otherwise act as UP
        }
        return BehaviorDelegate.onSwipe(evt);
    }

    private function openActions() as Void {
        if (!_ctl.isEngaged()) {
            Nav.openActions(_roomId);
        }
    }
}
