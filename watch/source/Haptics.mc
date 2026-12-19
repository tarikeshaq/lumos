import Toybox.Attention;
import Toybox.Lang;

// Named vibration patterns from the spec's Haptics table.
module Haptics {
    var _lastLimitMs as Number or Null = null;

    function engage() as Void {
        play([new Attention.VibeProfile(50, 50)]);
    }

    // Level hit 1 or 100. Rate-limited; returns true when it buzzed.
    function limit(nowMs as Number) as Boolean {
        if (!limitDue(nowMs, _lastLimitMs)) {
            return false;
        }
        _lastLimitMs = nowMs;
        play([new Attention.VibeProfile(100, 25)]);
        return true;
    }

    function limitDue(nowMs as Number, lastMs as Number or Null) as Boolean {
        return lastMs == null || nowMs - lastMs >= Config.LIMIT_BUZZ_MIN_INTERVAL_MS;
    }

    function lock() as Void {
        play([
            new Attention.VibeProfile(100, 50),
            new Attention.VibeProfile(0, 80),
            new Attention.VibeProfile(100, 50)
        ]);
    }

    // A calibration recording finished.
    function tick() as Void {
        play([new Attention.VibeProfile(70, 80)]);
    }

    function cancel() as Void {
        play([new Attention.VibeProfile(100, 150)]);
    }

    function fail() as Void {
        play([new Attention.VibeProfile(100, 300)]);
    }

    function play(profile as Array<Attention.VibeProfile>) as Void {
        if (Attention has :vibrate) {
            Attention.vibrate(profile);
        }
    }
}
