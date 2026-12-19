import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.WatchUi;

// Screen 2. Custom-drawn from the screen diameter D; the spec's coordinates
// are for D = 454, so every length is multiplied by D / 454.
class DimmerView extends WatchUi.View {
    private var _ctl as DimmerController;

    function initialize(ctl as DimmerController) {
        View.initialize();
        _ctl = ctl;
    }

    function onShow() as Void {
        _ctl.start();
    }

    function onHide() as Void {
        _ctl.hide();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var d = dc.getWidth();
        var s = d / 454.0;
        var c = d / 2;
        var engaged = _ctl.isEngaged();
        var on = _ctl.displayOn();
        var level = _ctl.displayLevel();

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        if (dc has :setAntiAlias) {
            dc.setAntiAlias(true);
        }

        // Arc: 270 degrees from 7:30 clockwise to 4:30. Garmin angles are
        // degrees counter-clockwise from 3 o'clock, so 7:30 is 225 and 4:30
        // is -45.
        var pen = Math.round(18 * s).toNumber();
        var r = Math.round(205 * s).toNumber();
        drawSweep(dc, c, r, pen, 100, Config.COLOR_TRACK);
        if (on) {
            drawSweep(dc, c, r, pen, level, engaged ? engagedColor() : Config.COLOR_IDLE);
        }

        if (!engaged) {
            drawStartTick(dc, d, s);
        }

        // Room name.
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(c, Math.round(120 * s), Graphics.FONT_SMALL, truncate(_ctl.roomName()),
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        // Level.
        var cy = Math.round(215 * s).toNumber();
        if (on) {
            drawLevel(dc, c, cy, level, d);
        } else {
            dc.drawText(c, cy, Graphics.FONT_LARGE, "Off", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // Status line and sync dot.
        dc.setColor(Config.COLOR_IDLE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(c, Math.round(305 * s), Graphics.FONT_XTINY, _ctl.statusText(),
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        drawDot(dc, c, Math.round(345 * s).toNumber(), Math.round(7 * s).toNumber(), s);
        _ctl.markDrawn();
    }

    private function engagedColor() as Number {
        if (!Config.AMBER_ON_MIP && !System.getDeviceSettings().requiresBurnInProtection) {
            return Graphics.COLOR_WHITE;
        }
        return Config.COLOR_AMBER;
    }

    // Filled arc for `percent` of the sweep, with round end caps.
    private function drawSweep(dc as Graphics.Dc, c as Number, r as Number, pen as Number, percent as Number, color as Number) as Void {
        if (percent < 1) {
            return;
        }
        var end = 225.0 - 2.7 * percent;
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(pen);
        dc.drawArc(c, c, r, Graphics.ARC_CLOCKWISE, 225, end < 0 ? end + 360 : end);
        capAt(dc, c, r, 225.0, pen);
        capAt(dc, c, r, end, pen);
    }

    private function capAt(dc as Graphics.Dc, c as Number, r as Number, deg as Float, pen as Number) as Void {
        var a = Math.toRadians(deg);
        dc.fillCircle(c + r * Math.cos(a), c - r * Math.sin(a), pen / 2);
    }

    // Short amber tick on the bezel at 2 o'clock (60 degrees), pointing at START.
    private function drawStartTick(dc as Graphics.Dc, d as Number, s as Float) as Void {
        var a = Math.toRadians(60.0);
        var c = d / 2.0;
        var outer = c - 1;
        var inner = outer - 26 * s;
        dc.setColor(Config.COLOR_AMBER, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(Math.round(4 * s).toNumber());
        dc.drawLine(c + inner * Math.cos(a), c - inner * Math.sin(a), c + outer * Math.cos(a), c - outer * Math.sin(a));
    }

    // Number in the largest number font that fits the layout, with a small
    // "%" to its right, baseline-aligned.
    private function drawLevel(dc as Graphics.Dc, c as Number, cy as Number, level as Number, d as Number) as Void {
        var font = numberFont(dc, d);
        var text = level.toString();
        var pct = Graphics.FONT_TINY;
        var w = dc.getTextWidthInPixels(text, font);
        var pw = dc.getTextWidthInPixels("%", pct);
        var gap = d / 90;
        var left = c - (w + gap + pw) / 2;
        var top = cy - dc.getFontHeight(font) / 2;
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(left, top, font, text, Graphics.TEXT_JUSTIFY_LEFT);
        var baseline = top + dc.getFontHeight(font) - Graphics.getFontDescent(font);
        dc.setColor(Config.COLOR_IDLE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(left + w + gap, baseline - (dc.getFontHeight(pct) - Graphics.getFontDescent(pct)), pct, "%", Graphics.TEXT_JUSTIFY_LEFT);
    }

    // The spec asks for FONT_NUMBER_THAI_HOT; fall back to smaller number
    // fonts when it would crowd the name and status line on small screens.
    private function numberFont(dc as Graphics.Dc, d as Number) as Graphics.FontType {
        var fonts = [Graphics.FONT_NUMBER_THAI_HOT, Graphics.FONT_NUMBER_HOT,
            Graphics.FONT_NUMBER_MEDIUM, Graphics.FONT_NUMBER_MILD] as Array<Graphics.FontType>;
        for (var i = 0; i < fonts.size() - 1; i++) {
            if (dc.getFontHeight(fonts[i]) <= d * Config.NUMBER_MAX_HEIGHT_FRAC) {
                return fonts[i];
            }
        }
        return fonts[fonts.size() - 1];
    }

    private function drawDot(dc as Graphics.Dc, c as Number, y as Number, r as Number, s as Float) as Void {
        var dot = _ctl.dot();
        var color = Config.COLOR_IDLE;
        if (dot == Dot.SENDING) {
            color = Config.COLOR_AMBER;
        } else if (dot == Dot.CONFIRMED) {
            color = Config.COLOR_GREEN;
        } else if (dot == Dot.FAILED) {
            color = Config.COLOR_RED;
        }
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        if (dot == Dot.IDLE) {
            dc.setPenWidth(s < 1.0 ? 1 : 2);
            dc.drawCircle(c, y, r);
        } else {
            dc.fillCircle(c, y, r);
        }
    }

    private function truncate(name as String) as String {
        if (name.length() <= Config.NAME_MAX_CHARS) {
            return name;
        }
        return name.substring(0, Config.NAME_MAX_CHARS - 1) + "...";
    }
}
