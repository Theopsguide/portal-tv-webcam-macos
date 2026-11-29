package com.portalcam;

import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;

/** Owned by the camera thread. Only immutable snapshots leave that thread. */
final class CameraSettings {
    private final Map<String, Integer> values = new LinkedHashMap<>();
    private int exposureMin;
    private int exposureMax;
    private double exposureStep;
    private int[] whiteBalanceModes = {1};
    private boolean autoFramingSupported;

    CameraSettings() {
        values.put("zoom", 100);
        values.put("brightness", 100);
        values.put("contrast", 100);
        values.put("mirror", 0);
        values.put("exposure", 0);
        values.put("whiteBalance", 1);
        values.put("autoFrame", 1);
    }

    void configure(int min, int max, double step, int[] modes, boolean canAutoFrame) {
        exposureMin = min;
        exposureMax = max;
        exposureStep = Double.isFinite(step) && step > 0 ? step : 0;
        whiteBalanceModes = modes.length == 0 ? new int[] {1} : modes.clone();
        autoFramingSupported = canAutoFrame;
        if (!valid("exposure", get("exposure"))) set("exposure", 0);
        if (!valid("whiteBalance", get("whiteBalance"))) set("whiteBalance", whiteBalanceModes[0]);
    }

    int get(String name) { return values.get(name); }

    void set(String name, int value) { values.put(name, value); }

    boolean valid(String name, int value) {
        switch (name) {
            case "zoom": return value >= 100 && value <= 200;
            case "brightness":
            case "contrast": return value >= 60 && value <= 140;
            case "mirror": return value == 0 || value == 1;
            case "exposure": return value >= exposureMin && value <= exposureMax;
            case "whiteBalance": return Arrays.stream(whiteBalanceModes).anyMatch(mode -> mode == value);
            case "autoFrame": return autoFramingSupported && (value == 0 || value == 1);
            default: return false;
        }
    }

    boolean usesAutoFraming() { return autoFramingSupported && get("autoFrame") == 1; }

    void disableAutoFraming() { autoFramingSupported = false; }

    String json() {
        StringBuilder result = new StringBuilder("{\"values\":{");
        String separator = "";
        for (Map.Entry<String, Integer> entry : values.entrySet()) {
            result.append(separator).append('"').append(entry.getKey()).append("\":").append(entry.getValue());
            separator = ",";
        }
        return result.append("},\"exposureMin\":").append(exposureMin)
                .append(",\"exposureMax\":").append(exposureMax)
                .append(",\"exposureStep\":").append(exposureStep)
                .append(",\"whiteBalanceModes\":").append(Arrays.toString(whiteBalanceModes))
                .append(",\"autoFramingSupported\":").append(autoFramingSupported)
                .append('}').toString();
    }
}
