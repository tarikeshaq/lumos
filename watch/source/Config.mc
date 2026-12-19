import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

// Every tunable from the spec ("Tunable constants") lives here, so tuning
// never touches logic. Times are milliseconds, angles degrees, accel milli-g.
module Config {
    // Sensing
    const SAMPLE_INTERVAL_MS = 50;
    const SMOOTHING = 0.3;
    const GRAVITY_MG = 1000.0;
    const MOTION_REJECT_MG = 200.0;

    // Mapping: arm travel (degrees) covering the full 0..100 span, by
    // sensitivity index 0 = Low, 1 = Medium (default), 2 = High.
    const RANGE_DEG = [90.0, 60.0, 40.0] as Array<Float>;
    const DEFAULT_SENSITIVITY = 1;
    const DISPLAY_HYSTERESIS = 0.75;
    const LEVEL_MIN = 1;
    const LEVEL_MAX = 100;

    // Lock detection
    const STILL_BAND_DEG = 4.0;
    const STILL_TIME_MS = 1200;
    const LOCK_GRACE_MS = 800;
    const ENGAGE_TIMEOUT_MS = 15000;
    const LOCKED_SHOW_MS = 1500;

    // Calibration
    const CALIBRATION_MIN_DELTA_MG = 500.0;

    // Send scheduler
    const MIN_SEND_CHANGE = 3;
    const MIN_SEND_SPACING_MS = 700;
    const FINAL_RETRY_DELAY_MS = 1000;
    const TRANSITION_MS = 400;

    // Dimmer buttons
    const STEP = 10;

    // Haptics
    const LIMIT_BUZZ_MIN_INTERVAL_MS = 1000;

    // Secrets come from watch/secrets/secrets.xml (gitignored).
    function relayUrl() as String {
        return WatchUi.loadResource(Rez.Strings.RelayUrl) as String;
    }

    function deviceKey() as String {
        return WatchUi.loadResource(Rez.Strings.DeviceKey) as String;
    }
}
