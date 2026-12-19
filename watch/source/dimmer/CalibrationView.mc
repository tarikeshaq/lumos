import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Sensor;
import Toybox.Timer;
import Toybox.WatchUi;

// Pure two-step flow: hang, then level. Each step records the smoothed
// gravity vector over CAL_RECORD_MS of samples.
class CalibrationFlow {
    private var _step as Number = 0;          // 0 = hang, 1 = level
    private var _recording as Boolean = false;
    private var _samples as Number = 0;
    private var _smoother as Smoother = new Smoother();
    private var _hang as Array<Float> = [0.0, 0.0, 0.0] as Array<Float>;
    private var _retry as Boolean = false;
    private var _result as [Number, Number] or Null = null;

    function initialize() {
    }

    // The view went away mid-recording: drop it so START works again.
    function abortRecording() as Void {
        _recording = false;
    }

    function isRecording() as Boolean {
        return _recording;
    }

    function result() as [Number, Number] or Null {
        return _result;
    }

    function prompt() as String {
        var text = _step == 0 ? "Let your arm hang.\nPress START." : "Hold your forearm level.\nPress START.";
        return _retry ? "Try again\n\n" + text : text;
    }

    // START pressed: begin recording the current step.
    function begin() as Void {
        if (_recording || _result != null) {
            return;
        }
        _smoother = new Smoother();
        _samples = 0;
        _recording = true;
    }

    // One accelerometer sample while recording. Returns true when the
    // recording for this step just finished.
    function addSample(sample as Array<Number>) as Boolean {
        if (!_recording) {
            return false;
        }
        _smoother.add(sample);
        _samples++;
        if (_samples * Config.SAMPLE_INTERVAL_MS < Config.CAL_RECORD_MS) {
            return false;
        }
        _recording = false;
        var v = _smoother.value();
        var snapshot = [v[0], v[1], v[2]] as Array<Float>;
        if (_step == 0) {
            _hang = snapshot;
            _step = 1;
            _retry = false;
        } else {
            _result = GestureEngine.calibrate(_hang, snapshot);
            if (_result == null) {
                _step = 0;
                _retry = true;
            }
        }
        return true;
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

    function onStart() as Void {
        if (_flow.isRecording() || _flow.result() != null) {
            return;
        }
        _flow.begin();
        var t = new Timer.Timer();
        t.start(method(:onTick), Config.SAMPLE_INTERVAL_MS, true);
        _timer = t;
        WatchUi.requestUpdate();
    }

    function onTick() as Void {
        var sample = Sensor.getInfo().accel;
        if (sample == null || !_flow.addSample(sample)) {
            return;
        }
        stopTimer();
        var result = _flow.result();
        if (result != null) {
            Store.setAxis(result[0]);
            Store.setSign(result[1]);
            finish();
        }
        WatchUi.requestUpdate();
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
        var text = _flow.isRecording() ? "Hold still..." : _flow.prompt();
        var area = new WatchUi.TextArea({
            :text => text,
            :color => Graphics.COLOR_WHITE,
            :font => [Graphics.FONT_MEDIUM, Graphics.FONT_SMALL, Graphics.FONT_TINY, Graphics.FONT_XTINY],
            :locX => w * 15 / 100,
            :locY => h * 20 / 100,
            :width => w * 70 / 100,
            :height => h * 60 / 100,
            :justification => Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER
        });
        area.draw(dc);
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
        WatchUi.popView(WatchUi.SLIDE_DOWN);
        return true;
    }
}
