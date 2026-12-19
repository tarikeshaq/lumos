import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;

// App-level errors. OK is 0 so `err == Err.OK` reads naturally.
module Err {
    enum {
        OK,
        NO_PHONE,
        TIMEOUT,
        BUSY,
        BAD_RESPONSE,
        BAD_REQUEST,
        BAD_KEY,
        NOT_FOUND,
        SLOW_DOWN,
        HUE_ERROR,
        REAUTH,
        HUE_TIMEOUT,
        UNKNOWN
    }

    // Short, user-facing text (status line, toast).
    function message(err as Number) as String {
        switch (err) {
            case NO_PHONE: return "Phone not connected";
            case TIMEOUT: return "No connection";
            case BUSY: return "Busy";
            case BAD_RESPONSE: return "Too many rooms";
            case BAD_REQUEST: return "App error";
            case BAD_KEY: return "Relay key rejected";
            case NOT_FOUND: return "Room not found";
            case SLOW_DOWN: return "Slow down";
            case HUE_ERROR: return "Hue unreachable";
            case HUE_TIMEOUT: return "Hue unreachable";
            case REAUTH: return "Re-link Hue";
            case OK: return "OK";
            default: return "App error";
        }
    }

    // Errors that replace the screen with a full-screen message.
    function isFatal(err as Number) as Boolean {
        return err == BAD_KEY || err == REAUTH;
    }
}

typedef WebData as Dictionary or String or Null or ByteArray or PersistedContent.Iterator;
typedef HueCallback as Method(result as Dictionary or Null, err as Number) as Void;

// All relay calls. At most one request outstanding per category (state
// commands vs reads); a second one in a busy category gets BUSY at once.
class HueClient {
    private var _stateCb as HueCallback or Null = null;
    private var _readCb as HueCallback or Null = null;

    function initialize() {
    }

    function getRooms(cb as HueCallback) as Void {
        read("/v1/rooms", cb);
    }

    function getRoom(id as String, cb as HueCallback) as Void {
        read("/v1/rooms/" + id, cb);
    }

    function getScenes(roomId as String, cb as HueCallback) as Void {
        read("/v1/rooms/" + roomId + "/scenes", cb);
    }

    function health(cb as HueCallback) as Void {
        read("/v1/health", cb);
    }

    // body fields: "on", "b", "ct", "tms" (see spec). State category.
    function setState(roomId as String, body as Dictionary<Object, Object>, cb as HueCallback) as Void {
        if (_stateCb != null) {
            cb.invoke(null, Err.BUSY);
            return;
        }
        _stateCb = cb;
        post("/v1/rooms/" + roomId + "/state", body, method(:onStateResponse));
    }

    // State category.
    function recallScene(sceneId as String, cb as HueCallback) as Void {
        if (_stateCb != null) {
            cb.invoke(null, Err.BUSY);
            return;
        }
        _stateCb = cb;
        post("/v1/scenes/" + sceneId + "/recall", {}, method(:onStateResponse));
    }

    function isStateBusy() as Boolean {
        return _stateCb != null;
    }

    // Pure mapping from makeWebRequest's code and parsed body to an Err.
    static function mapError(code as Number, body as WebData) as Number {
        if (code == 200) {
            return Err.OK;
        }
        if (code == -104) {
            return Err.NO_PHONE;
        }
        if (code == -2 || code == -3 || code == -300) {
            return Err.TIMEOUT;
        }
        if (code == -101) {
            return Err.BUSY;
        }
        if (code == -400 || code == -402 || code == -403) {
            return Err.BAD_RESPONSE;
        }
        // Relay errors: prefer the `err` code from the body, else the status.
        if (body instanceof Dictionary) {
            var e = body["err"];
            if (e instanceof String) {
                if (e.equals("bad_request")) { return Err.BAD_REQUEST; }
                if (e.equals("bad_key")) { return Err.BAD_KEY; }
                if (e.equals("not_found")) { return Err.NOT_FOUND; }
                if (e.equals("slow_down")) { return Err.SLOW_DOWN; }
                if (e.equals("hue_error")) { return Err.HUE_ERROR; }
                if (e.equals("reauth")) { return Err.REAUTH; }
                if (e.equals("hue_timeout")) { return Err.HUE_TIMEOUT; }
            }
        }
        switch (code) {
            case 400: return Err.BAD_REQUEST;
            case 401: return Err.BAD_KEY;
            // A bare 404 (no relay body) means a wrong URL or an unreachable host,
            // not a deleted room: only the relay's "not_found" drops the room.
            case 404: return Err.UNKNOWN;
            case 429: return Err.SLOW_DOWN;
            case 502: return Err.HUE_ERROR;
            case 503: return Err.REAUTH;
            case 504: return Err.HUE_TIMEOUT;
            default: return Err.UNKNOWN;
        }
    }

    function onReadResponse(code as Number, data as WebData) as Void {
        var cb = _readCb;
        _readCb = null;
        finish(cb, code, data);
    }

    function onStateResponse(code as Number, data as WebData) as Void {
        var cb = _stateCb;
        _stateCb = null;
        finish(cb, code, data);
    }

    private function finish(cb as HueCallback or Null, code as Number, data as WebData) as Void {
        Store.setLastErr(code);
        if (cb == null) {
            return;
        }
        var err = mapError(code, data);
        if (err == Err.OK) {
            cb.invoke(data instanceof Dictionary ? data : {}, Err.OK);
        } else {
            cb.invoke(null, err);
        }
    }

    private function read(path as String, cb as HueCallback) as Void {
        if (_readCb != null) {
            cb.invoke(null, Err.BUSY);
            return;
        }
        _readCb = cb;
        var options = {
            :method => Communications.HTTP_REQUEST_METHOD_GET,
            :headers => buildHeaders(false),
            :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
        };
        Communications.makeWebRequest(Config.relayUrl() + path, null, options, method(:onReadResponse));
    }

    private function post(path as String, body as Dictionary<Object, Object>, callback as Method(responseCode as Number, data as WebData) as Void) as Void {
        var options = {
            :method => Communications.HTTP_REQUEST_METHOD_POST,
            :headers => buildHeaders(true),
            :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
        };
        Communications.makeWebRequest(Config.relayUrl() + path, body, options, callback);
    }

    private function buildHeaders(json as Boolean) as Dictionary {
        var h = { "Authorization" => "Bearer " + Config.deviceKey() };
        if (json) {
            h["Content-Type"] = Communications.REQUEST_CONTENT_TYPE_JSON;
        }
        return h;
    }
}
