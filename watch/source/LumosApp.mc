import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

class LumosApp extends Application.AppBase {
    private var _hue as HueClient = new HueClient();

    function initialize() {
        AppBase.initialize();
    }

    function hueClient() as HueClient {
        return _hue;
    }

    function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        return Nav.initialView();
    }
}

// The shared relay client (one instance, so the one-in-flight rule holds).
function hueClient() as HueClient {
    return (Application.getApp() as LumosApp).hueClient();
}
