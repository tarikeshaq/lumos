import Toybox.Lang;
import Toybox.WatchUi;

// Navigation seam: the only place that knows which view follows which. Menus
// and the Dimmer step call these instead of constructing each other.
module Nav {
    function initialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        var last = Store.getLastRoom();
        if (last != null && Store.getRoom(last) != null) {
            return dimmerOrCalibration(last);
        }
        return RoomsMenu.initialView();
    }

    // Dimmer for a room (calibration first if the wrist was never
    // calibrated). replace swaps the top view instead of pushing.
    function openDimmer(roomId as String, replace as Boolean) as Void {
        var v = dimmerOrCalibration(roomId);
        show(v[0], v[1], replace);
    }

    function dimmerOrCalibration(roomId as String) as [WatchUi.Views, WatchUi.InputDelegates] {
        if (!Store.isCalibrated()) {
            var cal = new CalibrationView(roomId);
            return [cal, new CalibrationDelegate(cal)] as [WatchUi.Views, WatchUi.InputDelegates];
        }
        var ctl = new DimmerController(roomId, new DimmerIo());
        return [new DimmerView(ctl), new DimmerDelegate(ctl, roomId)] as [WatchUi.Views, WatchUi.InputDelegates];
    }

    // Rooms list (cache first, refreshed on open). replace swaps the top view.
    function openRooms(replace as Boolean) as Void {
        RoomsMenu.open(replace, false);
    }

    // Rooms list pushed from Actions ("Switch room"): choosing a room unwinds
    // Rooms and Actions and replaces the Dimmer with the chosen room.
    function openRoomPicker() as Void {
        RoomsMenu.open(false, true);
    }

    function openActions(roomId as String) as Void {
        ActionsMenu.open(roomId);
    }

    // From Actions: recalibrate, then pop back to Actions.
    function openCalibration() as Void {
        var cal = new CalibrationView(null);
        show(cal, new CalibrationDelegate(cal), false);
    }

    // A room was picked in the Rooms list.
    function roomChosen(roomId as String, switching as Boolean) as Void {
        Store.setLastRoom(roomId);
        if (switching) {
            WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
            WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
            openDimmer(roomId, true);
        } else {
            openDimmer(roomId, false);
        }
    }

    // Pops menus above the Dimmer (Actions = 1, Scenes/Warmth = 2).
    function popToDimmer(count as Number) as Void {
        for (var i = 0; i < count; i++) {
            WatchUi.popView(i == count - 1 ? WatchUi.SLIDE_DOWN : WatchUi.SLIDE_IMMEDIATE);
        }
    }

    function toast(text as String) as Void {
        if (WatchUi has :showToast) {
            WatchUi.showToast(text, null);
        }
    }

    function showMessage(text as String, replace as Boolean) as Void {
        show(new MessageView(text), new MessageDelegate(), replace);
    }

    // Full-screen handling shared by every screen. Returns true if err was
    // handled by navigating (bad key, re-link, room gone); otherwise the
    // caller shows a toast or status line. popFirst is how many views above
    // the Dimmer to drop before replacing it (Actions = 1).
    function handleError(err as Number, roomId as String or Null, popFirst as Number) as Boolean {
        if (err == Err.BAD_KEY) {
            showMessage("Relay key rejected", false);
            return true;
        }
        if (err == Err.REAUTH) {
            showMessage("Re-link Hue\n\nOpen the relay's /setup page on your phone", false);
            return true;
        }
        if (err == Err.NOT_FOUND && roomId != null) {
            Store.removeRoom(roomId);
            for (var i = 0; i < popFirst; i++) {
                WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
            }
            openRooms(true);
            return true;
        }
        return false;
    }

    function show(view as WatchUi.Views, delegate as WatchUi.InputDelegates, replace as Boolean) as Void {
        if (replace) {
            WatchUi.switchToView(view, delegate, WatchUi.SLIDE_IMMEDIATE);
        } else {
            WatchUi.pushView(view, delegate, WatchUi.SLIDE_UP);
        }
    }
}
