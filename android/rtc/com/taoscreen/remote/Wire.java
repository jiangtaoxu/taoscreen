package com.taoscreen.remote;

import org.json.JSONException;
import org.json.JSONObject;

final class Wire {
    static JSONObject json(Object... entries) {
        JSONObject value = new JSONObject();
        try {
            for (int i = 0; i < entries.length; i += 2) value.put((String) entries[i], entries[i + 1]);
        } catch (JSONException exception) {
            throw new IllegalArgumentException(exception);
        }
        return value;
    }
}
