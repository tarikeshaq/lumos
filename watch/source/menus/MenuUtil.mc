import Toybox.Lang;
import Toybox.WatchUi;

// Menu2 has no item count or clear, so this tracks the count itself.
class ListMenu extends WatchUi.Menu2 {
    private var _count as Number = 0;

    function initialize(title as String) {
        Menu2.initialize({ :title => title });
    }

    function add(item as WatchUi.MenuItem) as Void {
        addItem(item);
        _count++;
    }

    function clearAll() as Void {
        while (_count > 0) {
            deleteItem(0);
            _count--;
        }
    }
}

module MenuUtil {
    // New array sorted by lower-cased "n" (stable insertion sort; lists are tiny).
    function sortByName(list as Array<Dictionary>) as Array<Dictionary> {
        var out = list.slice(0, null) as Array<Dictionary>;
        for (var i = 1; i < out.size(); i++) {
            var cur = out[i];
            var key = (cur["n"] as String).toLower();
            var j = i - 1;
            while (j >= 0 && (out[j]["n"] as String).toLower().compareTo(key) > 0) {
                out[j + 1] = out[j];
                j--;
            }
            out[j + 1] = cur;
        }
        return out;
    }

    // "On · 62%" or "Off".
    function stateLabel(room as Dictionary) as String {
        if (room["on"] == true) {
            return "On · " + (room["b"] as Number).toString() + "%";
        }
        return "Off";
    }
}
