import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Sensor;
import Toybox.Timer;
import Toybox.WatchUi;

module CalState {
    const INTRO = 0;
    const HANG = 1;          // waiting for START on step 1
    const LEVEL = 2;         // waiting for START on step 2
    const RECORDING = 3;
    const VERIFY_OK = 4;     // calibrated; live indicator, START confirms
    const VERIFY_FAIL = 5;   // rejected; START restarts
}

// Pure flow: intro, hang, level, then verify. Each step records the smoothed
// gravity vector over CAL_RECORD_MS of samples and is rejected if the arm
// moved too much. Nothing is persisted here; the view does that on confirm().
class CalibrationFlow {
    private var _state as Number = CalState.INTRO;
    private var _step as Number = 0;          // 0 = hang, 1 = level
    private var _count as Number = 0;
    private var _smoother as Smoother = new Smoother();
    private var _lo as Array<Number> = [0, 0, 0] as Array<Number>;
    private var _hi as Array<Number> = [0, 0, 0] as Array<Number>;
    private var _hang as Array<Float> = [0.0, 0.0, 0.0] as Array<Float>;
    private var _error as Number = CalErr.OK;
    private var _result as CalResult or Null = null;
    private var _live as Smoother = new Smoother();

    function initialize() {
    }

    function state() as Number {
        return _state;
    }

    function step() as Number {
        return _step;
    }

    function isRecording() as Boolean {
        return _state == CalState.RECORDING;
    }

    // The view only needs the sample timer in these two states.
    function needsSamples() as Boolean {
        return _state == CalState.RECORDING || _state == CalState.VERIFY_OK;
    }

    // Reason shown on the current screen (CalErr.OK when none).
    function error() as Number {
        return _error;
    }

    function result() as CalResult or Null {
        return _result;
    }

    // The view went away mid-recording: drop it so START works again.
    function abortRecording() as Void {
        if (_state == CalState.RECORDING) {
            _state = _step == 0 ? CalState.HANG : CalState.LEVEL;
        }
    }

    // START: advance from the intro, start a recording, or restart after a
    // failure. Returns true when a recording began. (On the verify screen
    // START is confirm(), handled by the view.)
    function begin() as Boolean {
        if (_state == CalState.INTRO) {
            _state = CalState.HANG;
        } else if (_state == CalState.HANG || _state == CalState.LEVEL) {
            _smoother = new Smoother();
            _count = 0;
            _lo = [0, 0, 0] as Array<Number>;
            _hi = [0, 0, 0] as Array<Number>;
            _state = CalState.RECORDING;
            return true;
        } else if (_state == CalState.VERIFY_FAIL) {
            restart();
        }
        return false;
    }

    // BACK on the verify screen: throw the result away and start over.
    function redo() as Void {
        if (_state == CalState.VERIFY_OK) {
            restart();
        }
    }

    // START on the verify screen: the result to persist, else null.
    function confirm() as CalResult or Null {
        return _state == CalState.VERIFY_OK ? _result : null;
    }

    private function restart() as Void {
        _state = CalState.HANG;
        _step = 0;
        _error = CalErr.OK;
        _result = null;
    }

    // Recording progress 0..1.
    function progress() as Float {
        var p = (_count * Config.SAMPLE_INTERVAL_MS).toFloat() / Config.CAL_RECORD_MS;
        return p > 1.0 ? 1.0 : p;
    }

    // One accelerometer sample. While recording, returns true when the
    // recording just finished; on the verify screen it feeds the live
    // indicator.
    function addSample(sample as Array<Number>) as Boolean {
        if (_state == CalState.VERIFY_OK) {
            _live.add(sample);
            return false;
        }
        if (_state != CalState.RECORDING) {
            return false;
        }
        _count++;
        var elapsed = _count * Config.SAMPLE_INTERVAL_MS;
        if (elapsed > Config.CAL_SETTLE_MS) {
            if (_smoother.isEmpty()) {
                _lo = [sample[0], sample[1], sample[2]] as Array<Number>;
                _hi = [sample[0], sample[1], sample[2]] as Array<Number>;
            }
            _smoother.add(sample);
            for (var i = 0; i < 3; i++) {
                _lo[i] = sample[i] < _lo[i] ? sample[i] : _lo[i];
                _hi[i] = sample[i] > _hi[i] ? sample[i] : _hi[i];
            }
        }
        if (elapsed < Config.CAL_RECORD_MS) {
            return false;
        }
        finishRecording();
        return true;
    }

    private function finishRecording() as Void {
        _state = _step == 0 ? CalState.HANG : CalState.LEVEL;
        _error = CalErr.OK;
        for (var i = 0; i < 3; i++) {
            if (_hi[i] - _lo[i] > Config.CAL_MOTION_MAX_MG) {
                _error = CalErr.MOVED;
                return;
            }
        }
        var v = _smoother.value();
        var snapshot = [v[0], v[1], v[2]] as Array<Float>;
        if (_step == 0) {
            _hang = snapshot;
            _step = 1;
            _state = CalState.LEVEL;
            return;
        }
        var res = GestureEngine.calibrate(_hang, snapshot);
        if (res.ok()) {
            _result = res;
            _live = new Smoother();
            _state = CalState.VERIFY_OK;
        } else {
            _error = res.error;
            _state = CalState.VERIFY_FAIL;
        }
    }

    // Verify screen: how far the arm is raised under the new axis and sign,
    // 0 (hanging) .. 1 (level or higher).
    function liveFill() as Float {
        var res = _result;
        if (res == null || _live.isEmpty()) {
            return 0.0;
        }
        var v = _live.value();
        var mag = _live.magnitude();
        if (mag < 1.0) {
            return 0.0;
        }
        var r = res.sign * v[res.axis] / mag;
        r = r > 1.0 ? 1.0 : (r < -1.0 ? -1.0 : r);
        var deg = Math.asin(r) * 180.0 / Math.PI;
        var fill = ((deg + 90.0) / 90.0).toFloat();
        return fill > 1.0 ? 1.0 : (fill < 0.0 ? 0.0 : fill);
    }

    function title() as String {
        if (_state == CalState.INTRO) {
            return "Calibrate wrist";
        } else if (_state == CalState.VERIFY_OK) {
            return "Calibrated";
        } else if (_state == CalState.VERIFY_FAIL) {
            return "Try again";
        }
        return _step == 0 ? "Step 1/2" : "Step 2/2";
    }

    function body() as String {
        if (_state == CalState.INTRO) {
            return "2 quick steps.";
        } else if (_state == CalState.RECORDING) {
            return "Hold still";
        } else if (_state == CalState.VERIFY_OK) {
            return "Raise your arm: the bar should fill";
        } else if (_state == CalState.VERIFY_FAIL) {
            return CalErr.message(_error);
        }
        var text = _step == 0 ? "Let your arm hang straight down" : "Raise your forearm level, watch face up";
        return _error != CalErr.OK ? CalErr.message(_error) + ".\n" + text : text;
    }

    function hint() as String {
        if (_state == CalState.RECORDING) {
            return "";
        } else if (_state == CalState.VERIFY_OK) {
            return "START: done  BACK: redo";
        } else if (_state == CalState.VERIFY_FAIL) {
            return "START: try again";
        } else if (_state == CalState.INTRO) {
            return "Press START";
        }
        return "START, then hold still";
    }
}

// Screen for the calibration flow. roomId is the room to open the Dimmer for
// when done (first launch); null means it was opened from Actions and should
// just pop back.
class CalibrationView extends WatchUi.View {
    private var _roomId as String or Null;
    private var _flow as CalibrationFlow = new CalibrationFlow();
    private var _timer as Timer.Timer or Null = null;

    function initialize(roomId as String or Null) {
        View.initialize();
        _roomId = roomId;
    }

    // START or tap.
    function onStart() as Void {
        if (_flow.state() == CalState.VERIFY_OK) {
            var res = _flow.confirm();
            if (res != null) {
                Store.setAxis(res.axis);
                Store.setSign(res.sign);
                stopTimer();
                finish();
            }
            return;
        }
        _flow.begin();
        syncTimer();
        WatchUi.requestUpdate();
    }

    // BACK: redo from the verify screen, otherwise leave.
    function onBack() as Void {
        if (_flow.state() == CalState.VERIFY_OK) {
            _flow.redo();
            syncTimer();
            WatchUi.requestUpdate();
        } else {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
        }
    }

    function onTick() as Void {
        var sample = Sensor.getInfo().accel;
        if (sample == null) {
            return;
        }
        var wasRecording = _flow.isRecording();
        if (_flow.addSample(sample)) {
            if (_flow.state() == CalState.VERIFY_OK) {
                Haptics.lock();
            } else {
                Haptics.tick();
            }
            syncTimer();
        } else if (!wasRecording && _flow.state() != CalState.VERIFY_OK) {
            return;
        }
        WatchUi.requestUpdate();
    }

    function onShow() as Void {
        syncTimer();
    }

    function onHide() as Void {
        stopTimer();
        _flow.abortRecording();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        var w = dc.getWidth();
        var h = dc.getHeight();
        var state = _flow.state();
        var bad = state == CalState.VERIFY_FAIL || _flow.error() != CalErr.OK;
        var titleColor = state == CalState.VERIFY_OK ? Config.COLOR_GREEN : (bad ? Config.COLOR_RED : Config.COLOR_AMBER);
        dc.setColor(titleColor, Graphics.COLOR_BLACK);
        dc.drawText(w / 2, h * 13 / 100, Graphics.FONT_SMALL, _flow.title(),
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        var bodyTop = h * 24 / 100;
        var bodyH = h * 36 / 100;
        if (state == CalState.RECORDING || state == CalState.VERIFY_OK) {
            bodyH = h * 26 / 100;
        }
        var area = new WatchUi.TextArea({
            :text => _flow.body(),
            :color => Graphics.COLOR_WHITE,
            :font => [Graphics.FONT_SMALL, Graphics.FONT_TINY, Graphics.FONT_XTINY],
            :locX => w * 14 / 100,
            :locY => bodyTop,
            :width => w * 72 / 100,
            :height => bodyH,
            :justification => Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER
        });
        area.draw(dc);

        if (state == CalState.RECORDING) {
            drawRing(dc, w, h, _flow.progress());
        } else if (state == CalState.VERIFY_OK) {
            drawBar(dc, w, h, _flow.liveFill(), Config.COLOR_GREEN);
        }

        dc.setColor(Config.COLOR_IDLE, Graphics.COLOR_BLACK);
        dc.drawText(w / 2, h * 79 / 100, Graphics.FONT_XTINY, _flow.hint(),
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // Thin ring around the screen edge filling clockwise from 12 o'clock.
    private function drawRing(dc as Graphics.Dc, w as Number, h as Number, frac as Float) as Void {
        var r = w / 2 - 5;
        dc.setPenWidth(6);
        dc.setColor(Config.COLOR_TRACK, Graphics.COLOR_BLACK);
        dc.drawCircle(w / 2, h / 2, r);
        if (frac > 0.0) {
            dc.setColor(Config.COLOR_AMBER, Graphics.COLOR_BLACK);
            dc.drawArc(w / 2, h / 2, r, Graphics.ARC_CLOCKWISE, 90, 90 - (frac * 359.0).toNumber());
        }
        dc.setPenWidth(1);
    }

    private function drawBar(dc as Graphics.Dc, w as Number, h as Number, frac as Float, color as Number) as Void {
        var bw = w * 60 / 100;
        var bh = h * 7 / 100;
        var x = (w - bw) / 2;
        var y = h * 66 / 100;
        dc.setColor(Config.COLOR_TRACK, Graphics.COLOR_BLACK);
        dc.fillRectangle(x, y, bw, bh);
        var fw = (bw * frac).toNumber();
        if (fw > 0) {
            dc.setColor(color, Graphics.COLOR_BLACK);
            dc.fillRectangle(x, y, fw, bh);
        }
    }

    // One timer at a time, only while recording or on the verify screen.
    private function syncTimer() as Void {
        if (_flow.needsSamples()) {
            if (_timer == null) {
                var t = new Timer.Timer();
                t.start(method(:onTick), Config.SAMPLE_INTERVAL_MS, true);
                _timer = t;
            }
        } else {
            stopTimer();
        }
    }

    private function stopTimer() as Void {
        if (_timer != null) {
            (_timer as Timer.Timer).stop();
            _timer = null;
        }
    }

    // Calibrated: go on to the Dimmer, or back to Actions.
    private function finish() as Void {
        var roomId = _roomId;
        if (roomId != null) {
            Nav.openDimmer(roomId, true);
        } else {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
        }
    }
}

class CalibrationDelegate extends WatchUi.BehaviorDelegate {
    private var _view as CalibrationView;

    function initialize(view as CalibrationView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    // START or tap.
    function onSelect() as Boolean {
        _view.onStart();
        return true;
    }

    function onBack() as Boolean {
        _view.onBack();
        return true;
    }
}
