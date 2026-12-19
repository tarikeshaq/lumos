import Toybox.Lang;
import Toybox.Test;

// DimmerIo with every outside effect recorded instead of performed. Sends
// stay pending until the test completes them with ack().
class FakeIo extends DimmerIo {
    var now as Number = 0;
    var sample as Array<Number> or Null = gSample(0.0);
    var forceBusy as Boolean = false;
    var haptics as Array<Number> = [] as Array<Number>;
    var bodies as Array<Dictionary> = [] as Array<Dictionary>;
    var pending as Array<HueCallback> = [] as Array<HueCallback>;
    var sampling as Boolean = false;
    var uiDelay as Number or Null = null;
    var fetches as Number = 0;
    var handled as Number or Null = null;

    function initialize() {
        DimmerIo.initialize();
    }

    function nowMs() as Number {
        return now;
    }

    function readSample() as Array<Number> or Null {
        return sample;
    }

    function startSampleTimer() as Void {
        sampling = true;
    }

    function stopSampleTimer() as Void {
        sampling = false;
    }

    function scheduleUi(delayMs as Number) as Void {
        uiDelay = delayMs;
    }

    function cancelUi() as Void {
        uiDelay = null;
    }

    function haptic(kind as Number, nowMs as Number) as Void {
        haptics.add(kind);
    }

    function isStateBusy() as Boolean {
        return forceBusy || pending.size() > 0;
    }

    function sendState(roomId as String, body as Dictionary<Object, Object>, cb as HueCallback) as Void {
        bodies.add(body);
        pending.add(cb);
    }

    function fetchRoom(roomId as String, cb as HueCallback) as Void {
        fetches++;
    }

    function requestUpdate() as Void {
    }

    function handleError(err as Number, roomId as String) as Boolean {
        handled = err;
        return true;
    }

    // Completes the oldest pending send.
    function ack(err as Number) as Void {
        var cb = pending[0];
        pending = pending.slice(1, null);
        cb.invoke(err == Err.OK ? {} : null, err);
    }

    function lastBody() as Dictionary {
        return bodies[bodies.size() - 1];
    }

    function did(kind as Number) as Number {
        var n = 0;
        for (var i = 0; i < haptics.size(); i++) {
            if (haptics[i] == kind) {
                n++;
            }
        }
        return n;
    }
}

function dimHas(d as Dictionary, key as String, v as Object) as Boolean {
    var x = d[key] as Object or Null;
    return x != null && x.equals(v) ? true : false;
}

class DimRig {
    var io as FakeIo = new FakeIo();
    var ctl as DimmerController;

    // Room r1 at `b` percent, on or off; calibrated axis 0 sign +1, Medium.
    function initialize(on as Boolean, b as Number) {
        clearStore();
        Store.setRooms([testRoom("r1", "Lounge", on, b)] as Array<Dictionary>);
        Store.setAxis(0);
        Store.setSign(1);
        ctl = new DimmerController("r1", io);
    }

    // Hold tilt `deg` for `ms` at 20 Hz, completing each send with ackErr
    // (null: leave sends pending). Stops early if the session ends.
    function hold(deg as Float, ms as Number, ackErr as Number or Null) as Void {
        var end = io.now + ms;
        io.sample = gSample(deg);
        while (io.now < end && ctl.isEngaged()) {
            io.now += 50;
            ctl.tick();
            if (ackErr != null && io.pending.size() > 0) {
                io.ack(ackErr);
            }
        }
    }

    function level() as Number {
        var room = Store.getRoom("r1");
        return room != null ? room["b"] as Number : -1;
    }
}

(:test)
function dimmerEngageRaiseStillLocks(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    var engaged = r.ctl.isEngaged() && r.io.sampling && r.io.fetches == 0;
    r.hold(20.0, 800, Err.OK);   // raise: ~+33
    r.hold(20.0, 2000, Err.OK);  // hold still: locks after 1.2 s
    var level = r.ctl.displayLevel();
    logger.debug("level " + level + " bodies " + r.io.bodies);
    Test.assertMessage(engaged, "check 1: engaged");
    Test.assertMessage(r.ctl.state() == DimState.LOCKED, "check 2: r.ctl.state() == DimState.LOCKED");
    Test.assertMessage(!r.io.sampling, "check 3: !r.io.sampling");
    Test.assertMessage((level - 83).abs() <= 5, "check 4: (level - 83).abs() <= 5");
    Test.assertMessage(r.io.did(Buzz.ENGAGE) == 1, "check 5: r.io.did(Buzz.ENGAGE) == 1");
    Test.assertMessage(r.io.did(Buzz.LOCK) == 1, "check 6: r.io.did(Buzz.LOCK) == 1");
    Test.assertMessage(dimHas(r.io.lastBody(), "b", level), "check 7: dimHas(r.io.lastBody(), 'b', level)");
    Test.assertMessage(r.level() == level, "check 8: r.level() == level");
    return true;
}

(:test)
function dimmerLockedBannerReturnsToIdle(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    r.hold(20.0, 800, Err.OK);
    r.ctl.lockNow();
    var locked = r.ctl.state() == DimState.LOCKED && r.ctl.statusText().equals("Locked");
    r.io.now += Config.LOCKED_SHOW_MS;
    r.ctl.onUiTimer();
    Test.assertMessage(locked, "check 1: locked");
    Test.assertMessage(r.ctl.state() == DimState.IDLE, "check 2: r.ctl.state() == DimState.IDLE");
    return true;
}

(:test)
function dimmerBackRestoresB0WhenSent(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    r.hold(20.0, 800, Err.OK);
    var sent = r.io.bodies.size();
    var consumed = r.ctl.back();
    var cancelSent = r.io.lastBody();
    r.io.ack(Err.OK);
    logger.debug("sent " + sent + " restore " + cancelSent);
    Test.assertMessage(consumed, "check 1: consumed");
    Test.assertMessage(sent >= 1, "check 2: sent >= 1");
    Test.assertMessage(r.ctl.state() == DimState.IDLE, "check 3: r.ctl.state() == DimState.IDLE");
    Test.assertMessage(!r.io.sampling, "check 4: !r.io.sampling");
    Test.assertMessage(dimHas(cancelSent, "b", 50), "check 5: dimHas(cancelSent, 'b', 50)");
    Test.assertMessage(r.level() == 50, "check 6: r.level() == 50");
    Test.assertMessage(r.io.did(Buzz.CANCEL) == 1, "check 7: r.io.did(Buzz.CANCEL) == 1");
    return true;
}

(:test)
function dimmerBackSendsNothingWhenNothingSent(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    r.hold(0.0, 300, Err.OK);
    var consumed = r.ctl.back();
    var idleBack = r.ctl.back();
    Test.assertMessage(consumed, "check 1: consumed");
    Test.assertMessage(!idleBack, "check 2: !idleBack");
    Test.assertMessage(r.io.bodies.size() == 0, "check 3: r.io.bodies.size() == 0");
    Test.assertMessage(r.ctl.state() == DimState.IDLE, "check 4: r.ctl.state() == DimState.IDLE");
    return true;
}

(:test)
function dimmerTimeoutLocks(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    // Triangle wave between 0 and 20 degrees: never still for 1.2 s.
    var up = true;
    var deg = 0.0;
    while (r.io.now < 16000 && r.ctl.isEngaged()) {
        deg += up ? 0.5 : -0.5;
        if (deg >= 20.0 || deg <= 0.0) {
            up = !up;
        }
        r.hold(deg, 50, Err.OK);
    }
    logger.debug("locked at " + r.io.now);
    Test.assertMessage(r.ctl.state() == DimState.LOCKED, "check 1: r.ctl.state() == DimState.LOCKED");
    Test.assertMessage(r.io.now >= Config.ENGAGE_TIMEOUT_MS, "check 2: r.io.now >= Config.ENGAGE_TIMEOUT_MS");
    Test.assertMessage(r.io.now <= Config.ENGAGE_TIMEOUT_MS + 100, "check 3: r.io.now <= Config.ENGAGE_TIMEOUT_MS + 100");
    Test.assertMessage(r.io.did(Buzz.LOCK) == 1, "check 4: r.io.did(Buzz.LOCK) == 1");
    return true;
}

(:test)
function dimmerOffRoomFirstCommandTurnsOn(logger as Test.Logger) as Boolean {
    var r = new DimRig(false, 40);
    r.ctl.engage();
    r.hold(0.0, 100, null);
    var first = r.io.bodies[0];
    r.io.ack(Err.OK);
    r.hold(20.0, 1000, null);
    r.io.ack(Err.OK);
    r.hold(20.0, 800, null);
    var second = r.io.lastBody();
    var room = Store.getRoom("r1");
    logger.debug("first " + first + " second " + second);
    Test.assertMessage(dimHas(first, "on", true), "check 1: dimHas(first, 'on', true)");
    Test.assertMessage(dimHas(first, "b", 40), "check 2: dimHas(first, 'b', 40)");
    Test.assertMessage(r.io.bodies.size() >= 2, "check 3: r.io.bodies.size() >= 2");
    Test.assertMessage(!second.hasKey("on"), "check 4: !second.hasKey('on')");
    Test.assertMessage(room != null, "check 5: room != null");
    Test.assertMessage(room != null && dimHas(room, "on", true), "check 6: room on");
    return true;
}

(:test)
function dimmerFinalFailureRevertsToLastAcked(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    r.hold(20.0, 500, null);
    r.io.ack(Err.NO_PHONE);      // intermediate fails: dropped
    r.ctl.lockNow();
    var lockedLevel = r.ctl.displayLevel();
    r.io.ack(Err.NO_PHONE);      // final fails: retry after 1 s
    var retryDelay = r.io.uiDelay;
    r.io.now += 1000;
    r.ctl.onUiTimer();
    r.io.ack(Err.NO_PHONE);      // retry fails: reported
    logger.debug("locked at " + lockedLevel + " now " + r.ctl.displayLevel() + " delay " + retryDelay);
    Test.assertMessage(lockedLevel > 60, "check 1: lockedLevel > 60");
    Test.assertMessage(retryDelay == 1000, "check 2: retryDelay == 1000");
    Test.assertMessage(r.ctl.displayLevel() == 50, "check 3: r.ctl.displayLevel() == 50");
    Test.assertMessage(r.level() == 50, "check 4: r.level() == 50");
    Test.assertMessage(r.io.did(Buzz.FAIL) == 1, "check 5: r.io.did(Buzz.FAIL) == 1");
    Test.assertMessage(r.ctl.dot() == Dot.FAILED, "check 6: r.ctl.dot() == Dot.FAILED");
    Test.assertMessage(r.ctl.statusText().equals("Phone not connected"), "check 7: r.ctl.statusText().equals('Phone not connected')");
    return true;
}

(:test)
function dimmerHideWhileEngagedCancelsWithoutSending(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    r.hold(20.0, 500, Err.OK);
    var sent = r.io.bodies.size();
    r.ctl.hide();
    r.io.now += 3000;
    r.ctl.onUiTimer();
    Test.assertMessage(r.ctl.state() == DimState.IDLE, "check 1: r.ctl.state() == DimState.IDLE");
    Test.assertMessage(!r.io.sampling, "check 2: !r.io.sampling");
    Test.assertMessage(r.io.bodies.size() == sent, "check 3: r.io.bodies.size() == sent");
    Test.assertMessage(r.io.pending.size() == 0, "check 4: r.io.pending.size() == 0");
    return true;
}

(:test)
function dimmerStepSendsAndFatalErrorHandsOver(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.step(Config.STEP);
    var body = r.io.lastBody();
    r.io.ack(Err.OK);
    var up = r.level() == 60 && dimHas(body, "b", 60);
    r.ctl.step(-Config.STEP);
    r.io.ack(Err.BAD_KEY);
    Test.assertMessage(up, "check 1: up");
    Test.assertMessage(r.io.handled != null, "check 2: r.io.handled != null");
    Test.assertMessage(r.io.handled == Err.BAD_KEY, "check 3: r.io.handled == Err.BAD_KEY");
    return true;
}

// Feeds one full recording of a constant (optionally jittering) sample.
// Returns whether the recording finished on the last sample.
function calRecord(f as CalibrationFlow, sample as Array<Number>, jitter as Number) as Boolean {
    var n = Config.CAL_RECORD_MS / Config.SAMPLE_INTERVAL_MS;
    var done = false;
    for (var i = 0; i < n; i++) {
        var s = [sample[0] + (i % 2 == 0 ? jitter : -jitter), sample[1], sample[2]] as Array<Number>;
        done = f.addSample(s);
    }
    return done;
}

// Flow advanced to a given state with valid recordings.
function calFlowAtLevel() as CalibrationFlow {
    var f = new CalibrationFlow();
    f.begin();   // intro -> step 1
    f.begin();   // start recording
    calRecord(f, [-980, 60, 120] as Array<Number>, 0);
    return f;
}

(:test)
function calibrationFlowHappyPath(logger as Test.Logger) as Boolean {
    var f = new CalibrationFlow();
    Test.assertMessage(f.state() == CalState.INTRO, "intro");
    Test.assertMessage(!f.begin() && f.state() == CalState.HANG, "intro -> hang, no recording");
    Test.assertMessage(f.begin() && f.isRecording(), "recording starts");
    Test.assertMessage(calRecord(f, [-980, 60, 120] as Array<Number>, 0), "step 1 done");
    Test.assertMessage(f.state() == CalState.LEVEL && f.step() == 1, "now level step");
    Test.assertMessage(f.confirm() == null, "no confirm before verify");
    f.begin();
    Test.assertMessage(calRecord(f, [40, 70, 995] as Array<Number>, 0), "step 2 done");
    var res = f.result();
    Test.assertMessage(f.state() == CalState.VERIFY_OK, "verify");
    Test.assertMessage(res != null && res.axis == 0 && res.sign == 1, "axis 0 sign 1");
    Test.assertMessage(f.confirm() != null, "confirm available");
    return true;
}

(:test)
function calibrationFlowRejectsMotion(logger as Test.Logger) as Boolean {
    var f = new CalibrationFlow();
    f.begin();
    f.begin();
    // +-150 mg jitter is a 300 mg swing, over the 250 mg band.
    var done = calRecord(f, [-980, 60, 120] as Array<Number>, 150);
    Test.assertMessage(done, "recording ended");
    Test.assertMessage(f.state() == CalState.HANG && f.step() == 0, "still step 1");
    Test.assertMessage(f.error() == CalErr.MOVED, "moved");
    Test.assertMessage(f.body().find("Moved too much") != null, "body explains");
    // A steady repeat succeeds and clears the error.
    f.begin();
    calRecord(f, [-980, 60, 120] as Array<Number>, 20);
    Test.assertMessage(f.state() == CalState.LEVEL && f.error() == CalErr.OK, "repeat ok");
    // Same on the level step: stays on step 2 with the hang kept.
    f.begin();
    calRecord(f, [40, 70, 995] as Array<Number>, 200);
    Test.assertMessage(f.state() == CalState.LEVEL && f.step() == 1 && f.error() == CalErr.MOVED, "level moved");
    return true;
}

(:test)
function calibrationFlowFailureShowsReasonAndRestarts(logger as Test.Logger) as Boolean {
    var f = calFlowAtLevel();
    f.begin();
    calRecord(f, [-600, 0, 800] as Array<Number>, 0);   // forearm not level
    Test.assertMessage(f.state() == CalState.VERIFY_FAIL, "fail screen");
    Test.assertMessage(f.error() == CalErr.LEVEL_NOT_LEVEL, "reason");
    Test.assertMessage(f.body().find("level") != null, "body names the reason");
    Test.assertMessage(f.result() == null && f.confirm() == null, "nothing to persist");
    Test.assertMessage(!f.begin() && f.state() == CalState.HANG && f.step() == 0, "START restarts at step 1");
    Test.assertMessage(f.error() == CalErr.OK, "error cleared");
    return true;
}

(:test)
function calibrationFlowFlatBothStepsFails(logger as Test.Logger) as Boolean {
    var f = new CalibrationFlow();
    f.begin();
    f.begin();
    calRecord(f, [-300, 0, 900] as Array<Number>, 0);
    f.begin();
    calRecord(f, [0, 0, 1000] as Array<Number>, 0);
    return f.state() == CalState.VERIFY_FAIL && f.result() == null && f.error() == CalErr.LEVEL_NOT_LEVEL;
}

(:test)
function calibrationFlowConfirmOnlyOnVerify(logger as Test.Logger) as Boolean {
    var f = calFlowAtLevel();
    Test.assertMessage(f.confirm() == null, "level step");
    f.begin();
    calRecord(f, [40, 70, 995] as Array<Number>, 0);
    Test.assertMessage(f.confirm() != null, "verify ok");
    f.redo();
    Test.assertMessage(f.state() == CalState.HANG && f.result() == null && f.confirm() == null, "redo clears");
    return true;
}

(:test)
function calibrationFlowAbortReturnsToStep(logger as Test.Logger) as Boolean {
    var f = calFlowAtLevel();
    f.begin();
    f.addSample([40, 70, 995] as Array<Number>);
    f.abortRecording();
    Test.assertMessage(f.state() == CalState.LEVEL && !f.isRecording(), "back to level step");
    Test.assertMessage(f.begin() && f.isRecording(), "START works again");
    return true;
}

(:test)
function calibrationFlowLiveFillTracksArm(logger as Test.Logger) as Boolean {
    var f = calFlowAtLevel();
    f.begin();
    calRecord(f, [40, 70, 995] as Array<Number>, 0);
    for (var i = 0; i < 20; i++) {
        f.addSample([-1000, 0, 0] as Array<Number>);
    }
    var hanging = f.liveFill();
    for (var i = 0; i < 40; i++) {
        f.addSample([0, 0, 1000] as Array<Number>);
    }
    var level = f.liveFill();
    Test.assertMessage(hanging < 0.05, "empty when hanging");
    Test.assertMessage(level > 0.95, "full when level");
    return true;
}

(:test)
function calibrationFlowProgress(logger as Test.Logger) as Boolean {
    var f = new CalibrationFlow();
    f.begin();
    f.begin();
    Test.assertMessage(f.progress() == 0.0, "starts at 0");
    f.addSample([-980, 60, 120] as Array<Number>);
    Test.assertMessage(f.progress() > 0.0 && f.progress() < 1.0, "partway");
    return true;
}

(:test)
function dimmerOffRoomCancelTurnsBackOff(logger as Test.Logger) as Boolean {
    var r = new DimRig(false, 40);
    r.ctl.engage();
    r.hold(0.0, 100, null);
    r.io.ack(Err.OK);            // on:true, b:40 acknowledged
    r.ctl.back();
    var body = r.io.lastBody();
    r.io.ack(Err.OK);
    var room = Store.getRoom("r1");
    Test.assertMessage(r.io.bodies.size() == 2, "two sends");
    Test.assertMessage(dimHas(body, "on", false), "cancel sends on:false");
    Test.assertMessage(room != null && dimHas(room, "on", false), "cache off again");
    return true;
}

(:test)
function dimmerFatalErrorLatches(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.step(Config.STEP);
    r.io.ack(Err.BAD_KEY);
    var fetches = r.io.fetches;
    r.ctl.start();               // view shown again after BACK from the message
    r.ctl.engage();
    Test.assertMessage(r.io.fetches == fetches, "no refetch after fatal error");
    Test.assertMessage(!r.ctl.isEngaged(), "no engage after fatal error");
    return true;
}

(:test)
function dimmerEngageRefusedWhileCommandInFlight(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.io.forceBusy = true;
    r.ctl.engage();
    Test.assertMessage(!r.ctl.isEngaged() && !r.io.sampling, "not engaged");
    Test.assertMessage(r.io.bodies.size() == 0, "nothing sent");
    r.io.forceBusy = false;
    r.ctl.engage();
    Test.assertMessage(r.ctl.isEngaged(), "engages once clear");
    return true;
}

(:test)
function dimmerRefetchesAfterCommandClears(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.io.forceBusy = true;
    r.ctl.onRoom({ "on" => true, "b" => 30 }, Err.OK);   // stale: command running
    Test.assertMessage(r.level() == 50, "stale read dropped");
    Test.assertMessage(r.io.uiDelay == 500, "refetch scheduled");
    r.io.forceBusy = false;
    r.io.now += 500;
    r.ctl.onUiTimer();
    Test.assertMessage(r.io.fetches == 1, "refetched");
    r.ctl.onRoom({ "on" => true, "b" => 30 }, Err.OK);
    Test.assertMessage(r.level() == 30, "fresh read applied");
    return true;
}

(:test)
function dimmerHideKeepsCacheInSyncWithSentLevel(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.ctl.engage();
    r.hold(20.0, 100, null);
    var sent = r.io.lastBody()["b"] as Number;
    r.ctl.hide();
    r.io.ack(Err.OK);
    Test.assertMessage(sent > 50 && r.level() == sent, "cache follows the level actually sent");
    return true;
}

(:test)
function dimmerNoSensorStatus(logger as Test.Logger) as Boolean {
    var r = new DimRig(true, 50);
    r.io.sample = null;
    r.ctl.engage();
    Test.assertMessage(!r.ctl.isEngaged(), "not engaged");
    Test.assertMessage(r.ctl.statusText().equals("No motion data"), "status");
    return true;
}

(:test)
function levelOfGuardsOddValues(logger as Test.Logger) as Boolean {
    Test.assertMessage(Store.levelOf({ "b" => 62.4 }) == 62, "float");
    Test.assertMessage(Store.levelOf({ "b" => 70 }) == 70, "number");
    Test.assertMessage(Store.levelOf({}) == 50, "missing");
    Test.assertMessage(Store.levelOf(null) == 50, "null");
    return true;
}
