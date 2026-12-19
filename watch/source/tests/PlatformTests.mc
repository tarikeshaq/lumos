import Toybox.Application;
import Toybox.Lang;
import Toybox.Test;

function testRoom(id as String, name as String, on as Boolean, b as Number) as Dictionary {
    return { "id" => id, "n" => name, "on" => on, "b" => b, "ct" => false };
}

function eq(got as Object or Null, want as Object or Null) as Void {
    var same = got == null ? want == null : (want != null && got.equals(want));
    Test.assertMessage(same, "got " + got + ", want " + want);
}

function field(d as Dictionary or Null, key as String) as Object or Null {
    return d != null ? d[key] as Object or Null : null;
}

function count(a as Array or Null) as Number {
    return a != null ? a.size() : -1;
}

function clearStore() as Void {
    Application.Storage.deleteValue(Store.KEY_ROOMS);
    Application.Storage.deleteValue(Store.KEY_LAST_ROOM);
    Application.Storage.deleteValue(Store.KEY_AXIS);
    Application.Storage.deleteValue(Store.KEY_SIGN);
    Application.Storage.deleteValue(Store.KEY_SENS);
    Application.Storage.deleteValue(Store.KEY_LAST_ERR);
    Application.Storage.deleteValue(Store.KEY_SCENES_PREFIX + "r1");
}

(:test)
function mapErrorByCode(logger as Test.Logger) as Boolean {
    var cases = [
        [200, Err.OK], [-104, Err.NO_PHONE],
        [-2, Err.TIMEOUT], [-3, Err.TIMEOUT], [-300, Err.TIMEOUT],
        [-101, Err.BUSY],
        [-400, Err.BAD_RESPONSE], [-402, Err.BAD_RESPONSE], [-403, Err.BAD_RESPONSE],
        [400, Err.BAD_REQUEST], [401, Err.BAD_KEY], [404, Err.UNKNOWN], [429, Err.SLOW_DOWN],
        [502, Err.HUE_ERROR], [503, Err.REAUTH], [504, Err.HUE_TIMEOUT],
        [-1, Err.UNKNOWN], [500, Err.UNKNOWN], [0, Err.UNKNOWN]
    ] as Array<Array<Number> >;
    for (var i = 0; i < cases.size(); i++) {
        var got = HueClient.mapError(cases[i][0], null);
        Test.assertEqualMessage(got, cases[i][1], "code " + cases[i][0]);
    }
    return true;
}

(:test)
function mapErrorPrefersBodyErr(logger as Test.Logger) as Boolean {
    eq(HueClient.mapError(502, { "ok" => false, "err" => "reauth" }), Err.REAUTH);
    eq(HueClient.mapError(500, { "ok" => false, "err" => "bad_key" }), Err.BAD_KEY);
    eq(HueClient.mapError(404, { "ok" => false, "err" => "bogus" }), Err.UNKNOWN);
    eq(HueClient.mapError(404, { "ok" => false, "err" => "not_found" }), Err.NOT_FOUND);
    eq(HueClient.mapError(504, "not json"), Err.HUE_TIMEOUT);
    return true;
}

(:test)
function errMessages(logger as Test.Logger) as Boolean {
    eq(Err.message(Err.NO_PHONE), "Phone not connected");
    eq(Err.message(Err.BAD_KEY), "Relay key rejected");
    eq(Err.message(Err.REAUTH), "Re-link Hue");
    eq(Err.message(Err.UNKNOWN), "App error");
    Test.assert(Err.isFatal(Err.BAD_KEY));
    Test.assert(!Err.isFatal(Err.NO_PHONE));
    return true;
}

(:test)
function storeScalarsRoundTrip(logger as Test.Logger) as Boolean {
    clearStore();
    eq(Store.getLastRoom(), null);
    eq(Store.getSens(), Config.DEFAULT_SENSITIVITY);
    Test.assert(!Store.isCalibrated());
    Store.setLastRoom("r1");
    Store.setSens(2);
    Store.setAxis(1);
    Store.setSign(-1);
    Store.setLastErr(-104);
    eq(Store.getLastRoom(), "r1");
    eq(Store.getSens(), 2);
    eq(Store.getAxis(), 1);
    eq(Store.getSign(), -1);
    eq(Store.getLastErr(), -104);
    Test.assert(Store.isCalibrated());
    clearStore();
    return true;
}

(:test)
function storeRoomsAndUpdate(logger as Test.Logger) as Boolean {
    clearStore();
    eq(Store.getRooms(), null);
    Store.setRooms([testRoom("r1", "Office", false, 40), testRoom("r2", "Den", true, 62)]);
    eq(count(Store.getRooms()), 2);
    eq(field(Store.getRoom("r2"), "n"), "Den");
    eq(Store.getRoom("nope"), null);

    Store.updateRoom("r1", true, 75);
    eq(field(Store.getRoom("r1"), "on"), true);
    eq(field(Store.getRoom("r1"), "b"), 75);
    Store.updateRoom("r1", null, 20);
    eq(field(Store.getRoom("r1"), "on"), true);
    eq(field(Store.getRoom("r1"), "b"), 20);
    Store.updateRoom("r1", false, null);
    eq(field(Store.getRoom("r1"), "b"), 20);
    eq(field(Store.getRoom("r1"), "on"), false);
    Store.updateRoom("missing", true, 5);
    eq(count(Store.getRooms()), 2);
    clearStore();
    return true;
}

(:test)
function storeScenesAndRemoveRoom(logger as Test.Logger) as Boolean {
    clearStore();
    Store.setRooms([testRoom("r1", "Office", false, 40), testRoom("r2", "Den", true, 62)]);
    Store.setLastRoom("r1");
    Store.setScenes("r1", [{ "id" => "s1", "n" => "Relax" }]);
    eq(count(Store.getScenes("r1")), 1);
    eq(Store.getScenes("r2"), null);
    Store.removeRoom("r1");
    eq(count(Store.getRooms()), 1);
    eq(Store.getLastRoom(), null);
    eq(Store.getScenes("r1"), null);
    clearStore();
    return true;
}

(:test)
function roomsSortLastFirstThenAlpha(logger as Test.Logger) as Boolean {
    var rooms = [
        testRoom("a", "office", false, 1), testRoom("b", "Bedroom", false, 1),
        testRoom("c", "Kitchen", false, 1), testRoom("d", "attic", false, 1)
    ] as Array<Dictionary>;
    var plain = RoomsMenu.sorted(rooms, null);
    eq(field(plain[0], "id"), "d");
    eq(field(plain[1], "id"), "b");
    eq(field(plain[2], "id"), "c");
    eq(field(plain[3], "id"), "a");
    var withLast = RoomsMenu.sorted(rooms, "c");
    eq(field(withLast[0], "id"), "c");
    eq(field(withLast[1], "id"), "d");
    eq(field(withLast[3], "id"), "a");
    eq(RoomsMenu.sorted(rooms, "zzz").size(), 4);
    eq(field(rooms[0], "id"), "a");
    return true;
}

(:test)
function sublabelFormatting(logger as Test.Logger) as Boolean {
    eq(MenuUtil.stateLabel(testRoom("a", "A", true, 62)), "On · 62%");
    eq(MenuUtil.stateLabel(testRoom("a", "A", false, 62)), "Off");
    return true;
}

(:test)
function limitBuzzRateLimit(logger as Test.Logger) as Boolean {
    Test.assert(Haptics.limitDue(0, null));
    Test.assert(!Haptics.limitDue(999, 0));
    Test.assert(Haptics.limitDue(1000, 0));
    return true;
}
