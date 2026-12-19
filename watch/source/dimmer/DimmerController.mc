import Toybox.Lang;

module DimState {
    enum {
        IDLE,
        ENGAGED,
        LOCKED
    }
}

// Visual state of the sync dot.
module Dot {
    enum {
        IDLE,
        SENDING,
        CONFIRMED,
        FAILED
    }
}

// The Dimmer state machine (Idle, Engaged, Locked; Cancelled goes straight
// back to Idle). Time, samples, the relay, timers and vibration all come
// through DimmerIo, so tests drive it with a fake. Public entry points take
// no arguments: they read the clock and sensor from the io.
class DimmerController {
    private var _roomId as String;
    private var _io as DimmerIo;
    private var _sched as SendScheduler;
    private var _engine as GestureEngine or Null = null;

    private var _state as Number = DimState.IDLE;
    private var _engageMs as Number = 0;
    private var _b0 as Number = 50;
    private var _wasOn as Boolean = true;
    private var _needOn as Boolean = false;     // next command must carry on:true
    private var _cancelling as Boolean = false; // restoring b0 after BACK
    private var _flightOff as Boolean = false;  // in-flight command turns the room off
    private var _flightFinal as Boolean = false;
    private var _lockedUntilMs as Number or Null = null;
    private var _confirmUntilMs as Number or Null = null;
    private var _err as Number or Null = null;  // last failure, shown in the status line
    private var _drawnLevel as Number = -1;
    private var _drawnDot as Number = -1;

    function initialize(roomId as String, io as DimmerIo) {
        _roomId = roomId;
        _io = io;
        _sched = new SendScheduler(method(:sendLevel));
        _io.setHandlers(method(:tick), method(:onUiTimer));
    }

    // The view became visible: refresh the room (never blocks anything).
    function start() as Void {
        _io.fetchRoom(_roomId, method(:onRoom));
        _io.requestUpdate();
    }

    // The view went away. Leaving while engaged is a cancel without sending.
    function hide() as Void {
        if (_state == DimState.ENGAGED) {
            _io.stopSampleTimer();
            _state = DimState.IDLE;
            _sched.reset(_sched.lastAcked());
            rearm(_io.nowMs());
        }
    }

    function onStart() as Void {
        if (_state == DimState.ENGAGED) {
            lockNow();
        } else {
            engage();
        }
    }

    function engage() as Void {
        if (_state == DimState.ENGAGED || _sched.isBusy()) {
            return;
        }
        var sample = _io.readSample();
        if (sample == null) {
            _err = Err.UNKNOWN;
            _io.requestUpdate();
            return;
        }
        var now = _io.nowMs();
        var room = Store.getRoom(_roomId);
        _wasOn = roomOn(room);
        _b0 = clampLevel(room != null ? room["b"] as Number : 50);
        var axis = Store.getAxis();
        var sign = Store.getSign();
        var e = new GestureEngine(axis != null ? axis : 0, sign != null ? sign : 1, Config.RANGE_DEG[Store.getSens()]);
        e.engage(sample, _b0, now);
        _engine = e;
        // An off room has no acknowledged level: the first command turns it on.
        _sched.reset(_wasOn ? _b0 : 0);
        _needOn = !_wasOn;
        _cancelling = false;
        _err = null;
        _lockedUntilMs = null;
        _confirmUntilMs = null;
        _engageMs = now;
        _state = DimState.ENGAGED;
        _io.haptic(Buzz.ENGAGE, now);
        _io.startSampleTimer();
        _io.fetchRoom(_roomId, method(:onRoom));
        rearm(now);
        _io.requestUpdate();
    }

    // One 50 ms sample while engaged.
    function tick() as Void {
        var e = _engine;
        if (_state != DimState.ENGAGED || e == null) {
            return;
        }
        var now = _io.nowMs();
        var sample = _io.readSample();
        if (sample != null) {
            e.addSample(sample, now);
        }
        if (e.hitLimitEdge()) {
            _io.haptic(Buzz.LIMIT, now);
        }
        _sched.update(e.level(), now);
        if (_state != DimState.ENGAGED) {
            return;  // a fatal send error ended the session
        }
        if (now - _engageMs >= Config.ENGAGE_TIMEOUT_MS || e.isStill(now)) {
            lock(now);
            return;
        }
        if (e.level() != _drawnLevel || dot() != _drawnDot) {
            _io.requestUpdate();
        }
    }

    function lockNow() as Void {
        if (_state == DimState.ENGAGED) {
            lock(_io.nowMs());
        }
    }

    // BACK. Returns true when it was consumed (cancelling an engage).
    function back() as Boolean {
        if (_state != DimState.ENGAGED) {
            return false;
        }
        var now = _io.nowMs();
        _io.stopSampleTimer();
        _state = DimState.IDLE;
        _cancelling = true;
        _io.haptic(Buzz.CANCEL, now);
        _sched.cancel(_b0, now);
        rearm(now);
        _io.requestUpdate();
        return true;
    }

    // UP/DOWN: step the level by delta and send. Idle only.
    function step(delta as Number) as Void {
        if (_state != DimState.IDLE || _sched.isBusy() || _io.isStateBusy()) {
            return;
        }
        var now = _io.nowMs();
        var room = Store.getRoom(_roomId);
        var on = roomOn(room);
        var b = clampLevel(room != null ? room["b"] as Number : 50);
        var target = on ? clampLevel(b + delta) : b;
        if ((!on && delta < 0) || (on && target == b)) {
            _io.haptic(Buzz.LIMIT, now);
            return;
        }
        _wasOn = on;
        _b0 = b;
        _needOn = !on;
        _cancelling = false;
        _err = null;
        _sched.reset(on ? b : 0);
        Store.updateRoom(_roomId, true, target);
        _sched.finish(target, now);
        rearm(now);
        _io.requestUpdate();
    }

    function onUiTimer() as Void {
        var now = _io.nowMs();
        var until = _lockedUntilMs;
        if (_state == DimState.LOCKED && until != null && now >= until) {
            _state = DimState.IDLE;
            _lockedUntilMs = null;
        }
        var confirm = _confirmUntilMs;
        if (confirm != null && now >= confirm) {
            _confirmUntilMs = null;
        }
        _sched.poll(now);
        rearm(now);
        _io.requestUpdate();
    }

    // Scheduler sender: starts the real request.
    function sendLevel(level as Number, isFinal as Boolean) as Void {
        var body = {} as Dictionary<Object, Object>;
        if (_cancelling && !_wasOn) {
            body["on"] = false;
            _flightOff = true;
        } else {
            body["b"] = level;
            _flightOff = false;
            if (_needOn) {
                body["on"] = true;
            }
        }
        body["tms"] = Config.TRANSITION_MS;
        _flightFinal = isFinal;
        _io.sendState(_roomId, body, method(:onSendResult));
    }

    function onSendResult(result as Dictionary or Null, err as Number) as Void {
        var now = _io.nowMs();
        var ok = err == Err.OK;
        _sched.onResult(ok, now);
        if (ok) {
            _err = null;
            if (_flightOff) {
                Store.updateRoom(_roomId, false, null);
            } else {
                _needOn = false;
                Store.updateRoom(_roomId, true, _sched.lastAcked());
            }
            _confirmUntilMs = now + Config.CONFIRM_SHOW_MS;
        } else if (err == Err.BAD_KEY || err == Err.REAUTH || err == Err.NOT_FOUND) {
            abort(err);
            return;
        } else if (err != Err.BUSY || _flightFinal) {
            _err = err;
        }
        if (_sched.finalFailed()) {
            revert();
            _io.haptic(Buzz.FAIL, now);
        }
        rearm(now);
        _io.requestUpdate();
    }

    // Room refresh result. Ignored while a session or a send is running, so a
    // stale read cannot overwrite what the user is doing.
    function onRoom(result as Dictionary or Null, err as Number) as Void {
        if (err == Err.OK && result != null) {
            if (_state == DimState.IDLE && !_sched.isBusy() && !_io.isStateBusy()) {
                Store.updateRoom(_roomId, result["on"] as Boolean, result["b"] as Number);
            }
            if (_state != DimState.ENGAGED) {
                _err = null;
            }
        } else if (err == Err.BAD_KEY || err == Err.REAUTH || err == Err.NOT_FOUND) {
            abort(err);
            return;
        } else if (err != Err.BUSY) {
            _err = err;
        }
        _io.requestUpdate();
    }

    // Display accessors for the view.
    function state() as Number {
        return _state;
    }

    function isEngaged() as Boolean {
        return _state == DimState.ENGAGED;
    }

    function roomName() as String {
        var room = Store.getRoom(_roomId);
        return room != null ? room["n"] as String : "";
    }

    // The level to show: the live gesture level while engaged, else the
    // cache (kept in step with acknowledged sends).
    function displayLevel() as Number {
        var e = _engine;
        if (_state == DimState.ENGAGED && e != null) {
            return e.level();
        }
        var room = Store.getRoom(_roomId);
        return clampLevel(room != null ? room["b"] as Number : 50);
    }

    function displayOn() as Boolean {
        if (_state == DimState.ENGAGED) {
            return true;
        }
        var room = Store.getRoom(_roomId);
        return roomOn(room);
    }

    function dot() as Number {
        if (_err != null || _sched.syncState() == SyncState.FAILED) {
            return Dot.FAILED;
        }
        if (_sched.syncState() == SyncState.IN_FLIGHT) {
            return Dot.SENDING;
        }
        return _confirmUntilMs != null ? Dot.CONFIRMED : Dot.IDLE;
    }

    function statusText() as String {
        var err = _err;
        if (err != null) {
            return Err.message(err);
        }
        if (_state == DimState.ENGAGED) {
            return "Raise or lower arm";
        }
        if (_state == DimState.LOCKED) {
            return "Locked";
        }
        return displayOn() ? "Press START to dim" : "Press START to turn on";
    }

    // Marks what the view just drew, for the redraw-on-change check.
    function markDrawn() as Void {
        _drawnLevel = displayLevel();
        _drawnDot = dot();
    }

    private function lock(now as Number) as Void {
        var e = _engine;
        if (e == null) {
            return;
        }
        var level = e.level();
        _io.stopSampleTimer();
        _state = DimState.LOCKED;
        _lockedUntilMs = now + Config.LOCKED_SHOW_MS;
        _io.haptic(Buzz.LOCK, now);
        Store.updateRoom(_roomId, true, level);
        _sched.finish(level, now);
        rearm(now);
        _io.requestUpdate();
    }

    // The final send failed after its retry: show what the lights really do.
    private function revert() as Void {
        var acked = _sched.lastAcked();
        if (acked > 0) {
            Store.updateRoom(_roomId, true, acked);
        } else {
            Store.updateRoom(_roomId, false, null);
        }
    }

    // Fatal error (bad key, re-link, room gone): end the session and hand
    // over to the full-screen handling.
    private function abort(err as Number) as Void {
        _io.stopSampleTimer();
        _io.cancelUi();
        _state = DimState.IDLE;
        _sched.reset(_sched.lastAcked());
        _io.handleError(err, _roomId);
    }

    // One shared UI timer: fire at the earliest pending deadline.
    private function rearm(now as Number) as Void {
        var next = null as Number or Null;
        var until = _lockedUntilMs;
        if (_state == DimState.LOCKED && until != null) {
            next = until;
        }
        var confirm = _confirmUntilMs;
        if (confirm != null && (next == null || confirm < next)) {
            next = confirm;
        }
        var wake = _state == DimState.ENGAGED ? null : _sched.nextWakeMs();
        if (wake != null && (next == null || wake < next)) {
            next = wake;
        }
        if (next == null) {
            _io.cancelUi();
        } else {
            _io.scheduleUi(next - now < 1 ? 1 : next - now);
        }
    }

    private function roomOn(room as Dictionary or Null) as Boolean {
        return room == null || room["on"] == true ? true : false;
    }

    private function clampLevel(level as Number) as Number {
        return level < Config.LEVEL_MIN ? Config.LEVEL_MIN : (level > Config.LEVEL_MAX ? Config.LEVEL_MAX : level);
    }
}
