import Toybox.Lang;
import Toybox.Math;

// Per-axis exponential moving average of accelerometer samples (milli-g).
class Smoother {
    private var _v as Array<Float> = [0.0, 0.0, 0.0] as Array<Float>;
    private var _seeded as Boolean = false;

    function initialize() {
    }

    // The first sample seeds the average so there is no ramp-up from zero.
    function add(sample as Array<Number>) as Void {
        for (var i = 0; i < 3; i++) {
            var s = sample[i].toFloat();
            _v[i] = _seeded ? _v[i] + Config.SMOOTHING * (s - _v[i]) : s;
        }
        _seeded = true;
    }

    function value() as Array<Float> {
        return _v;
    }

    function magnitude() as Float {
        return Math.sqrt(_v[0] * _v[0] + _v[1] * _v[1] + _v[2] * _v[2]).toFloat();
    }
}

// Turns accelerometer samples into a brightness level. Pure: time is an
// argument, nothing is read from sensors or clocks.
class GestureEngine {
    private var _axis as Number;
    private var _sign as Number;
    private var _range as Float;
    private var _smoother as Smoother = new Smoother();

    private var _engageMs as Number = 0;
    private var _b0 as Number = 50;
    private var _t0 as Float = 0.0;
    private var _tilt as Float = 0.0;
    private var _raw as Float = 50.0;   // unrounded, clamped level
    private var _shown as Number = 50;  // level after display hysteresis
    private var _atLimit as Boolean = false;
    private var _edge as Boolean = false;
    // Recent smoothed tilts for stillness detection.
    private var _histMs as Array<Number> = [] as Array<Number>;
    private var _histTilt as Array<Float> = [] as Array<Float>;

    function initialize(axis as Number, sign as Number, rangeDeg as Float) {
        _axis = axis;
        _sign = sign;
        _range = rangeDeg;
    }

    // Axis with the largest change between hanging and level, signed so the
    // hanging reading is negative. Null when the change is too small.
    static function calibrate(hang as Array<Float>, level as Array<Float>) as [Number, Number] or Null {
        var axis = 0;
        var best = -1.0;
        for (var i = 0; i < 3; i++) {
            var d = (level[i] - hang[i]).abs();
            if (d > best) {
                best = d;
                axis = i;
            }
        }
        if (best < Config.CALIBRATION_MIN_DELTA_MG) {
            return null;
        }
        return [axis, hang[axis] <= 0 ? 1 : -1] as [Number, Number];
    }

    function engage(sample as Array<Number>, b0 as Number, nowMs as Number) as Void {
        _smoother = new Smoother();
        _smoother.add(sample);
        _engageMs = nowMs;
        _b0 = b0;
        _raw = b0.toFloat();
        _shown = b0;
        _tilt = tiltOf(_smoother.value(), _smoother.magnitude());
        _t0 = _tilt;
        _atLimit = b0 <= Config.LEVEL_MIN || b0 >= Config.LEVEL_MAX;
        _edge = false;
        _histMs = [nowMs] as Array<Number>;
        _histTilt = [_tilt] as Array<Float>;
    }

    function addSample(sample as Array<Number>, nowMs as Number) as Void {
        // Reject on the raw sample so one violent spike cannot leak into the
        // average (a smoothed spike of 1400 mg would only read 1120).
        var mag = Math.sqrt((sample[0] * sample[0] + sample[1] * sample[1] + sample[2] * sample[2]).toFloat());
        if ((mag - Config.GRAVITY_MG).abs() <= Config.MOTION_REJECT_MG) {
            _smoother.add(sample);
            _tilt = tiltOf(_smoother.value(), _smoother.magnitude());
        }
        recordHistory(nowMs);
        updateLevel();
    }

    private function tiltOf(v as Array<Float>, mag as Float) as Float {
        if (mag < 1.0) {
            return _tilt;
        }
        var r = _sign * v[_axis] / mag;
        r = r > 1.0 ? 1.0 : (r < -1.0 ? -1.0 : r);
        var deg = Math.asin(r) * 180.0 / Math.PI;
        return (deg > 90.0 ? 90.0 : (deg < -90.0 ? -90.0 : deg)).toFloat();
    }

    private function updateLevel() as Void {
        var u = _b0 + (_tilt - _t0) * 100.0 / _range;
        if (u >= Config.LEVEL_MAX || u <= Config.LEVEL_MIN) {
            // Re-anchor at the limit so moving back responds immediately.
            _b0 = u >= Config.LEVEL_MAX ? Config.LEVEL_MAX : Config.LEVEL_MIN;
            _t0 = _tilt;
            u = _b0.toFloat();
        }
        _raw = u;
        if ((u - _shown).abs() >= Config.DISPLAY_HYSTERESIS) {
            _shown = Math.round(u).toNumber();
        }
        var atLimit = _shown <= Config.LEVEL_MIN || _shown >= Config.LEVEL_MAX;
        if (atLimit && !_atLimit) {
            _edge = true;
        }
        _atLimit = atLimit;
    }

    private function recordHistory(nowMs as Number) as Void {
        _histMs.add(nowMs);
        _histTilt.add(_tilt);
        var keep = 0;
        while (keep < _histMs.size() - 1 && _histMs[keep] < nowMs - Config.STILL_TIME_MS) {
            keep++;
        }
        if (keep > 0) {
            _histMs = _histMs.slice(keep, null);
            _histTilt = _histTilt.slice(keep, null);
        }
    }

    function level() as Number {
        return _shown;
    }

    function rawLevel() as Float {
        return _raw;
    }

    function tilt() as Float {
        return _tilt;
    }

    function startLevel() as Number {
        return _b0;
    }

    // True once each time the level newly reaches 1 or 100; reading clears it.
    function hitLimitEdge() as Boolean {
        var e = _edge;
        _edge = false;
        return e;
    }

    // Smoothed tilt stayed in the still band for STILL_TIME_MS, and not
    // within LOCK_GRACE_MS of engaging.
    function isStill(nowMs as Number) as Boolean {
        if (nowMs - _engageMs < Config.LOCK_GRACE_MS || nowMs - _engageMs < Config.STILL_TIME_MS) {
            return false;
        }
        // The window must be covered by samples (not a gap in sampling).
        if (_histMs[0] > nowMs - Config.STILL_TIME_MS + 2 * Config.SAMPLE_INTERVAL_MS) {
            return false;
        }
        var lo = _histTilt[0];
        var hi = lo;
        for (var i = 0; i < _histTilt.size(); i++) {
            if (_histMs[i] < nowMs - Config.STILL_TIME_MS) {
                continue;
            }
            var t = _histTilt[i];
            lo = t < lo ? t : lo;
            hi = t > hi ? t : hi;
        }
        return hi - lo <= Config.STILL_BAND_DEG;
    }
}
