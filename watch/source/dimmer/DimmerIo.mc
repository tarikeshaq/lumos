import Toybox.Lang;
import Toybox.Sensor;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Haptic events the controller asks for.
module Buzz {
    enum {
        ENGAGE,
        LIMIT,
        LOCK,
        CANCEL,
        FAIL
    }
}

// Everything the DimmerController needs from the outside world: clock,
// accelerometer, the two timers, vibration, the relay and the screen. This
// is the real implementation; tests subclass it and override every method.
class DimmerIo {
    private var _onSample as Method() as Void or Null = null;
    private var _onUi as Method() as Void or Null = null;
    private var _sampleTimer as Timer.Timer or Null = null;
    private var _uiTimer as Timer.Timer or Null = null;

    function initialize() {
    }

    // The controller's timer callbacks.
    function setHandlers(onSample as Method() as Void, onUi as Method() as Void) as Void {
        _onSample = onSample;
        _onUi = onUi;
    }

    function nowMs() as Number {
        return System.getTimer();
    }

    function readSample() as Array<Number> or Null {
        return Sensor.getInfo().accel;
    }

    function startSampleTimer() as Void {
        stopSampleTimer();
        var cb = _onSample;
        if (cb != null) {
            _sampleTimer = new Timer.Timer();
            (_sampleTimer as Timer.Timer).start(cb, Config.SAMPLE_INTERVAL_MS, true);
        }
    }

    function stopSampleTimer() as Void {
        if (_sampleTimer != null) {
            (_sampleTimer as Timer.Timer).stop();
            _sampleTimer = null;
        }
    }

    // The shared one-shot UI timer; scheduling again replaces the pending one.
    function scheduleUi(delayMs as Number) as Void {
        cancelUi();
        var cb = _onUi;
        if (cb != null) {
            _uiTimer = new Timer.Timer();
            (_uiTimer as Timer.Timer).start(cb, delayMs < 50 ? 50 : delayMs, false);
        }
    }

    function cancelUi() as Void {
        if (_uiTimer != null) {
            (_uiTimer as Timer.Timer).stop();
            _uiTimer = null;
        }
    }

    function haptic(kind as Number, nowMs as Number) as Void {
        switch (kind) {
            case Buzz.ENGAGE: Haptics.engage(); break;
            case Buzz.LIMIT: Haptics.limit(nowMs); break;
            case Buzz.LOCK: Haptics.lock(); break;
            case Buzz.CANCEL: Haptics.cancel(); break;
            case Buzz.FAIL: Haptics.fail(); break;
        }
    }

    function sendState(roomId as String, body as Dictionary<Object, Object>, cb as HueCallback) as Void {
        hueClient().setState(roomId, body, cb);
    }

    function isStateBusy() as Boolean {
        return hueClient().isStateBusy();
    }

    function fetchRoom(roomId as String, cb as HueCallback) as Void {
        hueClient().getRoom(roomId, cb);
    }

    function requestUpdate() as Void {
        WatchUi.requestUpdate();
    }

    // Full-screen handling for bad key, re-link and a vanished room.
    function handleError(err as Number, roomId as String) as Boolean {
        return Nav.handleError(err, roomId, 0);
    }
}
