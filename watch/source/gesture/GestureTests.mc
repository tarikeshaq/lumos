import Toybox.Lang;
import Toybox.Math;
import Toybox.Test;

// Synthetic sample for tilt `deg` on axis 0, sign +1, in integer milli-g.
function gSample(deg as Float) as Array<Number> {
    var r = deg * Math.PI / 180.0;
    return [Math.round(1000.0 * Math.sin(r)).toNumber(), 0, Math.round(1000.0 * Math.cos(r)).toNumber()] as Array<Number>;
}

// Engine engaged at tilt 0 with level b0, range 60 (Medium).
function gEngine(b0 as Number) as GestureEngine {
    var e = new GestureEngine(0, 1, 60.0);
    e.engage(gSample(0.0), b0, 0);
    return e;
}

// Hold tilt `deg` at 20 Hz for `ms` after `fromMs`; returns the end time.
function gHold(e as GestureEngine, deg as Float, fromMs as Number, ms as Number) as Number {
    var t = fromMs;
    var s = gSample(deg);
    while (t < fromMs + ms) {
        t += 50;
        e.addSample(s, t);
    }
    return t;
}

(:test)
function engineRaiseThirtyAtMedium(logger as Test.Logger) as Boolean {
    var e = gEngine(30);
    gHold(e, 30.0, 0, 2000);
    logger.debug("level " + e.level());
    return (e.level() - 80).abs() <= 5;
}

(:test)
function engineLoweringDims(logger as Test.Logger) as Boolean {
    var e = gEngine(60);
    gHold(e, -15.0, 0, 2000);
    logger.debug("level " + e.level());
    return (e.level() - 35).abs() <= 5;
}

(:test)
function engineClampsAtBothLimits(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    gHold(e, 80.0, 0, 2000);
    var hi = e.level();
    e = gEngine(50);
    gHold(e, -80.0, 0, 2000);
    logger.debug("hi " + hi + " lo " + e.level());
    return hi == 100 && e.level() == 1;
}

(:test)
function engineReanchorsAtLimit(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    var t = gHold(e, 60.0, 0, 2000);  // way past 100
    // A few degrees back down must dim at once (5 deg = ~8 points).
    gHold(e, 55.0, t, 1500);
    logger.debug("level " + e.level());
    return e.level() < 95 && e.level() >= 85;
}

(:test)
function engineLimitEdgeFiresOnce(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    var t = 0;
    var edges = 0;
    var s = gSample(50.0);
    for (var i = 0; i < 60; i++) {
        t += 50;
        e.addSample(s, t);
        if (e.hitLimitEdge()) {
            edges++;
        }
    }
    logger.debug("edges " + edges);
    return edges == 1 && !e.hitLimitEdge();
}

(:test)
function engineRejectsViolentMotion(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    gHold(e, 10.0, 0, 1000);
    var tilt = e.tilt();
    var lvl = e.level();
    e.addSample([0, 0, 1400] as Array<Number>, 1050);
    e.addSample([1200, 800, 900] as Array<Number>, 1100);
    return e.tilt() == tilt && e.level() == lvl;
}

(:test)
function engineHysteresisHoldsShownLevel(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    // Tilt that maps to about 60.0, then wobble +-0.5 points (0.3 deg).
    var t = gHold(e, 6.0, 0, 1500);
    var base = e.level();
    var s = [gSample(6.3), gSample(5.7)];
    var changes = 0;
    for (var i = 0; i < 40; i++) {
        t += 50;
        e.addSample(s[i % 2], t);
        if (e.level() != base) {
            changes++;
        }
    }
    logger.debug("base " + base + " changes " + changes);
    return changes == 0;
}

(:test)
function engineLocksAfterStillTime(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    var t = gHold(e, 0.0, 0, 1100);
    var early = e.isStill(t);
    t = gHold(e, 0.0, t, 100);
    logger.debug("t " + t + " early " + early);
    return !early && e.isStill(t);
}

(:test)
function engineNoLockInGrace(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    var t = gHold(e, 0.0, 0, 700);
    return !e.isStill(t);
}

(:test)
function engineJitterWithinBandIsStill(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    var t = 0;
    var s = [gSample(-1.5), gSample(1.5)];
    for (var i = 0; i < 30; i++) {
        t += 50;
        e.addSample(s[i % 2], t);
    }
    return e.isStill(t);
}

(:test)
function engineMovementResetsStillness(logger as Test.Logger) as Boolean {
    var e = gEngine(50);
    var t = gHold(e, 0.0, 0, 1500);
    var wasStill = e.isStill(t);
    t = gHold(e, 20.0, t, 300);  // move
    var afterMove = e.isStill(t);
    t = gHold(e, 20.0, t, 1000);
    var notYet = e.isStill(t);
    t = gHold(e, 20.0, t, 300);
    logger.debug("" + wasStill + afterMove + notYet);
    return wasStill && !afterMove && !notYet && e.isStill(t);
}

(:test)
function calibrateRightAndLeftWrist(logger as Test.Logger) as Boolean {
    var right = GestureEngine.calibrate([-1000.0, 0.0, 50.0] as Array<Float>, [0.0, 20.0, 1000.0] as Array<Float>);
    var left = GestureEngine.calibrate([1000.0, 0.0, 50.0] as Array<Float>, [0.0, 20.0, 1000.0] as Array<Float>);
    return right != null && left != null && right[0] == 0 && right[1] == 1 && left[0] == 0 && left[1] == -1;
}

(:test)
function calibrateDetectsOtherAxis(logger as Test.Logger) as Boolean {
    var r = GestureEngine.calibrate([100.0, -950.0, 0.0] as Array<Float>, [100.0, 20.0, 0.0] as Array<Float>);
    return r != null && r[0] == 1 && r[1] == 1;
}

(:test)
function calibrateTryAgainWhenSmall(logger as Test.Logger) as Boolean {
    return GestureEngine.calibrate([-300.0, 0.0, 900.0] as Array<Float>, [0.0, 0.0, 950.0] as Array<Float>) == null;
}

// Scheduler fixture: records sends, owner completes them via onResult.
class SchedulerRig {
    var sent as Array<Number> = [] as Array<Number>;
    var finals as Array<Boolean> = [] as Array<Boolean>;
    var s as SendScheduler;

    function initialize(room as Number) {
        s = new SendScheduler(method(:onSend));
        s.reset(room);
    }

    function onSend(level as Number, isFinal as Boolean) as Void {
        sent.add(level);
        finals.add(isFinal);
    }
}

(:test)
function schedSingleFlightAndMinChange(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.update(52, 0);           // under 3 points: nothing
    var none = r.sent.size() == 0;
    r.s.update(53, 50);          // sends
    r.s.update(60, 100);         // in flight: held
    r.s.update(70, 150);
    return none && r.sent.size() == 1 && r.sent[0] == 53 && r.s.syncState() == SyncState.IN_FLIGHT;
}

(:test)
function schedSpacingAndLatestWins(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.update(60, 0);
    r.s.onResult(true, 100);     // fast ack
    r.s.update(70, 200);         // too soon (700 ms spacing)
    r.s.update(80, 400);
    r.s.update(90, 650);
    var held = r.sent.size() == 1;
    r.s.poll(700);
    logger.debug("sent " + r.sent);
    return held && r.sent.size() == 2 && r.sent[1] == 90 && r.s.lastAcked() == 60 && r.s.nextWakeMs() == null;
}

(:test)
function schedSweepStaysUnderFiveRequests(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(1);
    var doneAt = -1;
    for (var t = 0; t <= 3000; t += 50) {
        if (doneAt >= 0 && t >= doneAt) {
            r.s.onResult(true, t);
            doneAt = -1;
        }
        var before = r.sent.size();
        r.s.update(1 + (99 * t) / 3000, t);
        if (r.sent.size() > before) {
            doneAt = t + 400;
        }
    }
    logger.debug("sweep requests " + r.sent.size() + " " + r.sent);
    return r.sent.size() <= 5;
}

(:test)
function schedFinalIgnoresMinChangeAndWaits(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.update(60, 0);                 // in flight
    r.s.finish(61, 100);               // 1 point from last sent, but not acked
    var waiting = r.sent.size() == 1;
    r.s.onResult(true, 300);
    return waiting && r.sent.size() == 2 && r.sent[1] == 61 && r.finals[1] && !r.finals[0];
}

(:test)
function schedFinalSkippedWhenAlreadyAcked(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.update(60, 0);
    r.s.onResult(true, 100);
    r.s.finish(60, 200);
    return r.sent.size() == 1 && r.s.nextWakeMs() == null && !r.s.isBusy();
}

(:test)
function schedFinalFailureRetriedOnceThenReported(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.finish(70, 0);
    r.s.onResult(false, 400);
    var wake = r.s.nextWakeMs();
    r.s.poll(1000);                    // before the 1 s delay: no retry
    var early = r.sent.size() == 1;
    r.s.poll(1400);
    var retried = r.sent.size() == 2;
    r.s.onResult(false, 1800);
    r.s.poll(5000);
    return wake == 1400 && early && retried && r.sent.size() == 2 && r.s.finalFailed()
        && r.s.syncState() == SyncState.FAILED && !r.s.isBusy();
}

(:test)
function schedFinalRetrySucceeds(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.finish(70, 0);
    r.s.onResult(false, 400);
    r.s.poll(1400);
    r.s.onResult(true, 1700);
    return !r.s.finalFailed() && r.s.lastAcked() == 70 && r.s.syncState() == SyncState.CONFIRMED;
}

(:test)
function schedIntermediateFailureDropped(logger as Test.Logger) as Boolean {
    var r = new SchedulerRig(50);
    r.s.update(60, 0);
    r.s.onResult(false, 300);
    r.s.poll(2000);
    return r.sent.size() == 1 && r.s.syncState() == SyncState.FAILED && r.s.lastAcked() == 50
        && r.s.nextWakeMs() == null;
}

(:test)
function schedCancelSendsB0OnlyIfSent(logger as Test.Logger) as Boolean {
    var a = new SchedulerRig(50);
    a.s.cancel(50, 100);
    var nothing = a.sent.size() == 0;
    var b = new SchedulerRig(50);
    b.s.update(70, 0);
    b.s.onResult(true, 200);
    b.s.cancel(50, 300);
    return nothing && b.sent.size() == 2 && b.sent[1] == 50 && b.finals[1];
}
