package com.taoscreen.remote;

import android.net.Uri;
import android.os.Build;
import android.util.Base64;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.IOException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;

import okhttp3.HttpUrl;
import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import org.webrtc.PeerConnection;

final class TaoApi {
    static final String OFFICIAL = "https://taoscreen.xujiangtao.com";
    private static final MediaType JSON = MediaType.get("application/json; charset=utf-8");
    private static final OkHttpClient HTTP = new OkHttpClient.Builder()
            .followRedirects(false).followSslRedirects(false)
            .callTimeout(20, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build();

    record Peer(String id, String name) {}
    record Credentials(String email, String access, String refresh, Instant expires) {}
    record OAuth(String provider, String state, String verifier, long started) {}

    static final class ApiError extends IOException {
        final int status;
        ApiError(int status, String message) { super(message); this.status = status; }
    }

    private final HttpUrl origin;
    private final String deviceId;
    interface RefreshListener { void save() throws Exception; }

    private Credentials credentials;
    private RefreshListener refreshListener;

    TaoApi(String server, String deviceId) throws IOException {
        HttpUrl url = HttpUrl.parse(server.trim());
        if (url == null || !url.encodedUsername().isEmpty() || !url.encodedPassword().isEmpty()
                || !url.encodedPath().equals("/") || url.query() != null || url.fragment() != null) {
            throw new IOException("请填写 TaoScreen 服务的完整地址");
        }
        boolean localDebug = BuildConfig.DEBUG && url.scheme().equals("http")
                && url.host().equals("127.0.0.1");
        if (!url.isHttps() && !localDebug) throw new IOException("服务地址需要使用 HTTPS");
        origin = url;
        this.deviceId = deviceId;
    }

    String server() { return origin.toString(); }
    Credentials credentials() { return credentials; }
    void onRefresh(RefreshListener listener) { refreshListener = listener; }
    void restore(Credentials value) { credentials = value; }

    JSONObject providers() throws Exception {
        if (!request("/health/ready", null, null).optString("service").equals("taoscreen")) {
            throw new IOException("此地址未返回 TaoScreen 服务标识");
        }
        return request("/v1/auth/providers", null, null);
    }

    void login(String email, String password) throws Exception {
        credentials = decode(request("/v1/auth/login", json(
                "email", email, "password", password, "device_id", deviceId,
                "device_name", deviceName()), null), null);
    }

    OAuth newOAuth(String provider) {
        return new OAuth(provider, secret(), secret(), System.currentTimeMillis());
    }

    Uri startOAuth(OAuth oauth) throws Exception {
        String path = "/v1/auth/oauth/" + oauth.provider();
        byte[] hash = MessageDigest.getInstance("SHA-256").digest(oauth.verifier().getBytes(java.nio.charset.StandardCharsets.US_ASCII));
        JSONObject result = request(path + "/start", json("state", oauth.state(),
                "code_challenge", base64(hash), "device_id", deviceId, "device_name", deviceName()), null);
        HttpUrl url = HttpUrl.parse(result.getString("authorization_url"));
        if (url == null || !url.scheme().equals(origin.scheme()) || !url.host().equals(origin.host())
                || url.port() != origin.port() || !url.encodedUsername().isEmpty() || !url.encodedPassword().isEmpty()
                || url.fragment() != null || !url.encodedPath().equals(path + "/authorize")
                || url.querySize() != 1 || !validSecret(url.queryParameter("ticket"))) {
            throw new IOException("服务端返回的授权地址无效");
        }
        return Uri.parse(url.toString());
    }

    void finishOAuth(OAuth oauth, Uri uri) throws Exception {
        if (!"taoscreen".equals(uri.getScheme()) || !"auth".equals(uri.getEncodedAuthority())
                || !"/callback".equals(uri.getEncodedPath()) || uri.getFragment() != null
                || uri.getQueryParameters("state").size() != 1
                || !oauth.state().equals(uri.getQueryParameter("state"))
                || System.currentTimeMillis() - oauth.started() >= 300_000L) {
            throw new IOException("登录回调无效或已过期，请重新登录");
        }
        if (uri.getQueryParameterNames().size() == 2 && uri.getQueryParameters("error").size() == 1) {
            throw new IOException("第三方登录未完成，请重试或联系服务管理员");
        }
        String code = uri.getQueryParameter("code");
        if (uri.getQueryParameterNames().size() != 2 || uri.getQueryParameters("code").size() != 1
                || !validSecret(code)) throw new IOException("登录回调缺少有效授权码");
        credentials = decode(request("/v1/auth/oauth/" + oauth.provider() + "/exchange",
                json("code", code, "state", oauth.state(), "code_verifier", oauth.verifier()), null), null);
    }

    List<Peer> peers() throws Exception {
        JSONArray values = request("/v1/desktop/peers", null, access()).getJSONArray("peers");
        List<Peer> peers = new ArrayList<>();
        for (int i = 0; i < values.length(); i++) {
            JSONObject peer = values.getJSONObject(i);
            if (Boolean.FALSE.equals(peer.opt("can_host"))) continue;
            peers.add(new Peer(peer.getString("id"), peer.getString("name")));
        }
        return peers;
    }

    List<PeerConnection.IceServer> iceServers() throws Exception {
        JSONArray values = request("/v1/desktop/config", null, access()).getJSONArray("ice_servers");
        List<PeerConnection.IceServer> servers = new ArrayList<>();
        for (int i = 0; i < values.length(); i++) {
            JSONObject item = values.getJSONObject(i);
            JSONArray entries = item.getJSONArray("urls");
            List<String> urls = new ArrayList<>();
            for (int j = 0; j < entries.length(); j++) urls.add(entries.getString(j));
            servers.add(PeerConnection.IceServer.builder(urls)
                    .setUsername(item.optString("username")).setPassword(item.optString("credential")).createIceServer());
        }
        return servers;
    }

    WebSocket openSignal(WebSocketListener listener) throws Exception {
        HttpUrl signalUrl = origin.newBuilder().encodedPath("/v1/desktop/signal")
                .addQueryParameter("role", "viewer").addQueryParameter("presence", "1").build();
        Request request = requestBuilder(signalUrl.encodedPath(), access()).url(signalUrl).build();
        return HTTP.newWebSocket(request, listener);
    }

    void logout() throws Exception {
        request("/v1/auth/logout", new JSONObject(), access());
        credentials = null;
    }

    private String access() throws Exception {
        if (credentials == null) throw new ApiError(401, "请登录 TaoScreen");
        if (credentials.expires().isBefore(Instant.now().plusSeconds(30))) {
            credentials = decode(request("/v1/auth/refresh", json("refresh_token", credentials.refresh()), null),
                    credentials.email());
            if (refreshListener != null) refreshListener.save();
        }
        return credentials.access();
    }

    private Credentials decode(JSONObject value, String previousEmail) throws Exception {
        String email = previousEmail != null ? previousEmail : value.getString("email");
        String access = value.getString("access_token");
        String refresh = value.getString("refresh_token");
        Instant expiry = Instant.parse(value.getString("access_expires_at"));
        if ((previousEmail == null && !deviceId.equals(value.getString("device_id"))) || email.trim().isEmpty()
                || !validSecret(access) || !validSecret(refresh) || !expiry.isAfter(Instant.now())) {
            throw new IOException("服务端返回的登录凭据无效");
        }
        return new Credentials(email, access, refresh, expiry);
    }

    private JSONObject request(String path, JSONObject body, String bearer) throws Exception {
        Request.Builder builder = requestBuilder(path, bearer);
        if (body != null) builder.post(RequestBody.create(body.toString(), JSON));
        try (Response response = HTTP.newCall(builder.build()).execute()) {
            if (!response.isSuccessful()) {
                JSONObject error = new JSONObject();
                if (response.body() != null && response.header("Content-Type", "").contains("application/json")) {
                    error = new JSONObject(response.body().string());
                }
                throw new ApiError(response.code(), error.optString("message", "服务请求失败（" + response.code() + "）"));
            }
            if (response.body() == null) return new JSONObject();
            String content = response.body().string();
            return content.trim().isEmpty() ? new JSONObject() : new JSONObject(content);
        }
    }

    private Request.Builder requestBuilder(String path, String bearer) {
        Request.Builder builder = new Request.Builder().url(origin.newBuilder().encodedPath(path).build())
                .header("Accept-Language", "zh-CN");
        if (bearer != null) builder.header("Authorization", "Bearer " + bearer);
        return builder;
    }

    static JSONObject json(Object... entries) {
        JSONObject value = new JSONObject();
        try {
            for (int i = 0; i < entries.length; i += 2) value.put((String) entries[i], entries[i + 1]);
        } catch (JSONException exception) {
            throw new IllegalArgumentException(exception);
        }
        return value;
    }

    private static String deviceName() { return "Android · " + Build.MODEL; }
    private static String secret() {
        byte[] bytes = new byte[32];
        new SecureRandom().nextBytes(bytes);
        return base64(bytes);
    }
    private static String base64(byte[] bytes) {
        return Base64.encodeToString(bytes, Base64.URL_SAFE | Base64.NO_PADDING | Base64.NO_WRAP);
    }
    private static boolean validSecret(String value) {
        if (value == null || !value.matches("[A-Za-z0-9_-]{43}")) return false;
        return base64(Base64.decode(value, Base64.URL_SAFE)).equals(value);
    }
}
