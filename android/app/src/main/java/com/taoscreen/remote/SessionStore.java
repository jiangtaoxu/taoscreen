package com.taoscreen.remote;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import org.json.JSONObject;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.time.Instant;
import java.util.UUID;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

final class SessionStore {
    private static final String ALIAS = "taoscreen-android-session";
    private final SharedPreferences data;

    SessionStore(Context context) {
        data = context.getSharedPreferences("taoscreen", Context.MODE_PRIVATE);
    }

    String deviceId() {
        String id = data.getString("device_id", null);
        if (id != null) return id;
        id = UUID.randomUUID().toString();
        data.edit().putString("device_id", id).apply();
        return id;
    }

    String lastServer() { return data.getString("server", TaoApi.OFFICIAL); }

    void rememberServer(String server) { data.edit().putString("server", server).apply(); }

    TaoApi load(String deviceId) throws Exception {
        JSONObject saved = read("session");
        if (saved == null) return null;
        TaoApi api = new TaoApi(saved.getString("server"), deviceId);
        api.restore(new TaoApi.Credentials(saved.getString("email"), saved.getString("access"),
                saved.getString("refresh"), Instant.parse(saved.getString("expires"))));
        return api;
    }

    void save(TaoApi api) throws Exception {
        TaoApi.Credentials value = api.credentials();
        write("session", TaoApi.json("server", api.server(), "email", value.email(), "access", value.access(),
                "refresh", value.refresh(), "expires", value.expires().toString()));
    }

    void saveOAuth(TaoApi api, TaoApi.OAuth oauth) throws Exception {
        write("oauth", TaoApi.json("server", api.server(), "provider", oauth.provider(),
                "state", oauth.state(), "verifier", oauth.verifier(), "started", oauth.started()));
    }

    JSONObject oauth() throws Exception { return read("oauth"); }
    void clearOAuth() { data.edit().remove("oauth").apply(); }
    void clearSession() throws IOException {
        if (!data.edit().remove("session").commit()) throw new IOException("无法清除本机登录凭据");
    }

    private JSONObject read(String name) throws Exception {
        String encoded = data.getString(name, null);
        if (encoded == null) return null;
        String[] parts = encoded.split(":", 2);
        if (parts.length != 2) throw new IOException("本机登录凭据格式无效");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP)));
        cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
        return new JSONObject(new String(cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)), StandardCharsets.UTF_8));
    }

    private void write(String name, JSONObject value) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, key());
        cipher.updateAAD(name.getBytes(StandardCharsets.UTF_8));
        byte[] encrypted = cipher.doFinal(value.toString().getBytes(StandardCharsets.UTF_8));
        String encoded = Base64.encodeToString(cipher.getIV(), Base64.NO_WRAP) + ":" + Base64.encodeToString(encrypted, Base64.NO_WRAP);
        if (!data.edit().putString(name, encoded).commit()) throw new IOException("无法保存本机登录凭据");
    }

    private SecretKey key() throws Exception {
        KeyStore keyStore = KeyStore.getInstance("AndroidKeyStore");
        keyStore.load(null);
        SecretKey existing = (SecretKey) keyStore.getKey(ALIAS, null);
        if (existing != null) return existing;
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
        return generator.generateKey();
    }
}
