import Toybox.Application;
import Toybox.Lang;

// Typed wrapper over Application.Storage for the keys in the spec's "Stored
// data" table. Pure data access: no views, no network.
module Store {
    const KEY_ROOMS = "rooms";
    const KEY_LAST_ROOM = "lastRoom";
    const KEY_AXIS = "axis";
    const KEY_SIGN = "sign";
    const KEY_SENS = "sens";
    const KEY_LAST_ERR = "lastErr";
    const KEY_SCENES_PREFIX = "scenes:";

    // Rooms, as returned by the relay: {"id","n","on","b","ct"}.
    function getRooms() as Array<Dictionary> or Null {
        var v = Application.Storage.getValue(KEY_ROOMS);
        return v instanceof Array ? v as Array<Dictionary> : null;
    }

    function setRooms(rooms as Array<Dictionary>) as Void {
        Application.Storage.setValue(KEY_ROOMS, rooms as Application.Storage.ValueType);
    }

    function getRoom(id as String) as Dictionary or Null {
        var rooms = getRooms();
        if (rooms == null) {
            return null;
        }
        for (var i = 0; i < rooms.size(); i++) {
            var room = rooms[i];
            if (id.equals(room["id"] as String)) {
                return room;
            }
        }
        return null;
    }

    // Brightness of a room dictionary as a Number; 50 when missing or odd.
    function levelOf(room as Dictionary or Null) as Number {
        var v = room != null ? room["b"] as Object or Null : null;
        if (v instanceof Number) {
            return v;
        }
        if (v instanceof Float || v instanceof Double) {
            return v.toNumber();
        }
        return 50;
    }

    // Updates the cached on/brightness of one room. A null argument leaves
    // that field unchanged. No-op when the room is not cached.
    function updateRoom(id as String, on as Boolean or Null, b as Number or Null) as Void {
        var rooms = getRooms();
        if (rooms == null) {
            return;
        }
        for (var i = 0; i < rooms.size(); i++) {
            var room = rooms[i];
            if (id.equals(room["id"] as String)) {
                if (on != null) {
                    room["on"] = on;
                }
                if (b != null) {
                    room["b"] = b;
                }
                setRooms(rooms);
                return;
            }
        }
    }

    // Drops a room (deleted or renamed in the Hue app) and its scenes, and
    // forgets it as the last room.
    function removeRoom(id as String) as Void {
        var rooms = getRooms();
        if (rooms != null) {
            var kept = [] as Array<Dictionary>;
            for (var i = 0; i < rooms.size(); i++) {
                if (!id.equals(rooms[i]["id"] as String)) {
                    kept.add(rooms[i]);
                }
            }
            setRooms(kept);
        }
        if (id.equals(getLastRoom() as String)) {
            Application.Storage.deleteValue(KEY_LAST_ROOM);
        }
        Application.Storage.deleteValue(KEY_SCENES_PREFIX + id);
    }

    function getLastRoom() as String or Null {
        var v = Application.Storage.getValue(KEY_LAST_ROOM);
        return v instanceof String ? v : null;
    }

    function setLastRoom(id as String) as Void {
        Application.Storage.setValue(KEY_LAST_ROOM, id);
    }

    // Calibration: forearm axis 0..2 and direction 1 / -1. Null until calibrated.
    function getAxis() as Number or Null {
        var v = Application.Storage.getValue(KEY_AXIS);
        return v instanceof Number ? v : null;
    }

    function setAxis(axis as Number) as Void {
        Application.Storage.setValue(KEY_AXIS, axis);
    }

    function getSign() as Number or Null {
        var v = Application.Storage.getValue(KEY_SIGN);
        return v instanceof Number ? v : null;
    }

    function setSign(sign as Number) as Void {
        Application.Storage.setValue(KEY_SIGN, sign);
    }

    function isCalibrated() as Boolean {
        return getAxis() != null && getSign() != null;
    }

    // Sensitivity index 0 = Low, 1 = Medium, 2 = High.
    function getSens() as Number {
        var v = Application.Storage.getValue(KEY_SENS);
        if (v instanceof Number && v >= 0 && v <= 2) {
            return v;
        }
        return Config.DEFAULT_SENSITIVITY;
    }

    function setSens(sens as Number) as Void {
        Application.Storage.setValue(KEY_SENS, sens);
    }

    function getScenes(roomId as String) as Array<Dictionary> or Null {
        var v = Application.Storage.getValue(KEY_SCENES_PREFIX + roomId);
        return v instanceof Array ? v as Array<Dictionary> : null;
    }

    function setScenes(roomId as String, scenes as Array<Dictionary>) as Void {
        Application.Storage.setValue(KEY_SCENES_PREFIX + roomId, scenes as Application.Storage.ValueType);
    }

    // Last response code seen from makeWebRequest, shown in About.
    function getLastErr() as Number or Null {
        var v = Application.Storage.getValue(KEY_LAST_ERR);
        return v instanceof Number ? v : null;
    }

    function setLastErr(code as Number) as Void {
        if (getLastErr() == code) {
            return;
        }
        Application.Storage.setValue(KEY_LAST_ERR, code);
    }
}
