import Toybox.Lang;

module SyncState {
    const IDLE = 0;
    const IN_FLIGHT = 1;
    const CONFIRMED = 2;
    const FAILED = 3;
}

// Decides when a level is worth sending. Pure: time is an argument; the
// owner starts the real request in the sender callback and reports back via
// onResult. Call poll() on timer ticks, and at nextWakeMs() when idle.
class SendScheduler {
    private var _send as Method(level as Number, isFinal as Boolean) as Void;
    private var _inFlight as Boolean = false;
    private var _flightLevel as Number = 0;
    private var _flightFinal as Boolean = false;
    private var _lastSent as Number = 0;
    private var _lastAcked as Number = 0;
    private var _lastStartMs as Number or Null = null;
    private var _latest as Number or Null = null;   // newest engaged level
    private var _finalPending as Boolean = false;
    private var _finalLevel as Number = 0;
    private var _finalRetried as Boolean = false;
    private var _finalFailed as Boolean = false;
    private var _retryAtMs as Number or Null = null;
    private var _anySent as Boolean = false;
    private var _state as Number = SyncState.IDLE;

    function initialize(sender as Method(level as Number, isFinal as Boolean) as Void) {
        _send = sender;
    }

    // Start a new engage session; the room is currently at `level`.
    function reset(level as Number) as Void {
        _inFlight = false;
        _lastSent = level;
        _lastAcked = level;
        _lastStartMs = null;
        _latest = null;
        _finalPending = false;
        _finalRetried = false;
        _finalFailed = false;
        _retryAtMs = null;
        _anySent = false;
        _state = SyncState.IDLE;
    }

    // Newest engaged level, once per gesture sample.
    function update(level as Number, nowMs as Number) as Void {
        _latest = level;
        pump(nowMs);
    }

    // Locked: make sure the room ends at `level`.
    function finish(level as Number, nowMs as Number) as Void {
        _latest = null;
        _finalLevel = level;
        _finalPending = true;
        pump(nowMs);
    }

    // Cancelled: restore b0, but only if something went out.
    function cancel(b0 as Number, nowMs as Number) as Void {
        _latest = null;
        if (_anySent) {
            finish(b0, nowMs);
        }
    }

    function poll(nowMs as Number) as Void {
        pump(nowMs);
    }

    function onResult(ok as Boolean, nowMs as Number) as Void {
        if (!_inFlight) {
            return;
        }
        _inFlight = false;
        if (ok) {
            _lastAcked = _flightLevel;
            _state = SyncState.CONFIRMED;
        } else {
            _state = SyncState.FAILED;
            if (_flightFinal) {
                if (_finalRetried) {
                    _finalPending = false;
                    _finalFailed = true;
                } else {
                    _finalRetried = true;
                    _retryAtMs = nowMs + Config.FINAL_RETRY_DELAY_MS;
                }
            }
        }
        pump(nowMs);
    }

    // Earliest time poll() must run even if nothing else happens, or null.
    function nextWakeMs() as Number or Null {
        if (_inFlight) {
            return null;
        }
        if (_retryAtMs != null) {
            return _retryAtMs;
        }
        if (_finalPending) {
            return 0;
        }
        if (_latest != null && _lastStartMs != null && needsSend(_latest as Number)) {
            return (_lastStartMs as Number) + Config.MIN_SEND_SPACING_MS;
        }
        return null;
    }

    function syncState() as Number {
        return _state;
    }

    function lastAcked() as Number {
        return _lastAcked;
    }

    function finalFailed() as Boolean {
        return _finalFailed;
    }

    function isBusy() as Boolean {
        return _inFlight || _finalPending;
    }

    private function needsSend(level as Number) as Boolean {
        return (level - _lastSent).abs() >= Config.MIN_SEND_CHANGE;
    }

    private function start(level as Number, isFinal as Boolean, nowMs as Number) as Void {
        _inFlight = true;
        _flightLevel = level;
        _flightFinal = isFinal;
        _lastSent = level;
        _lastStartMs = nowMs;
        _anySent = true;
        _state = SyncState.IN_FLIGHT;
        _send.invoke(level, isFinal);
    }

    private function pump(nowMs as Number) as Void {
        if (_inFlight) {
            return;
        }
        if (_finalPending) {
            if (_retryAtMs != null) {
                if (nowMs < (_retryAtMs as Number)) {
                    return;
                }
                _retryAtMs = null;
            }
            if (_finalLevel == _lastAcked) {
                _finalPending = false;  // room already there
                return;
            }
            // The final send ignores the 3-point rule and the spacing.
            start(_finalLevel, true, nowMs);
            return;
        }
        var latest = _latest;
        if (latest != null && needsSend(latest)) {
            var last = _lastStartMs;
            if (last == null || nowMs - last >= Config.MIN_SEND_SPACING_MS) {
                start(latest, false, nowMs);
            }
        }
    }
}
