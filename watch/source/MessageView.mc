import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

// Full-screen message: black background, white wrapped text. BACK pops it.
class MessageView extends WatchUi.View {
    private var _text as String;
    private var _area as WatchUi.TextArea or Null = null;

    function initialize(text as String) {
        View.initialize();
        _text = text;
    }

    function setText(text as String) as Void {
        _text = text;
        if (_area != null) {
            _area.setText(text);
        }
        WatchUi.requestUpdate();
    }

    function onLayout(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        _area = new WatchUi.TextArea({
            :text => _text,
            :color => Graphics.COLOR_WHITE,
            :font => [Graphics.FONT_MEDIUM, Graphics.FONT_SMALL, Graphics.FONT_TINY, Graphics.FONT_XTINY],
            :locX => w * 15 / 100,
            :locY => h * 20 / 100,
            :width => w * 70 / 100,
            :height => h * 60 / 100,
            :justification => Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER
        });
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        if (_area != null) {
            _area.draw(dc);
        }
    }
}

class MessageDelegate extends WatchUi.BehaviorDelegate {
    function initialize() {
        BehaviorDelegate.initialize();
    }
}
