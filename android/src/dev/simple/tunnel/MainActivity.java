package dev.simple.tunnel;
import android.app.Activity;
import android.app.AlarmManager;
import android.content.Intent;
import android.net.Uri;
import android.net.VpnService;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import org.json.JSONObject;

public class MainActivity extends Activity {
    private static final int VPN_CONSENT = 1, NOTIFICATIONS = 2, EXACT_ALARM = 3;
    private WebView web;
    static volatile String uiError = "";

    @Override public void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().setStatusBarColor(0xff101827);
        getWindow().setNavigationBarColor(0xff101827);
        web = new WebView(this);
        setContentView(web);
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setAllowFileAccess(false);
        web.getSettings().setAllowContentAccess(false);
        web.getSettings().setBlockNetworkLoads(true);
        web.addJavascriptInterface(new Bridge(), "App");
        web.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) { return true; }
        });
        web.loadUrl("file:///android_asset/index.html");
    }

    private interface Change { void run() throws Exception; }

    /** Возвращает текст ошибки или пустую строку. */
    private static String attempt(Change change) {
        try {
            change.run();
            uiError = "";
            return "";
        } catch (Exception e) {
            return e.getMessage() == null ? "Не удалось выполнить действие." : e.getMessage();
        }
    }

    private static void requireIdle() throws Exception {
        if (TunnelService.active || TunnelService.busy) throw new Exception("Сначала отключите VPN.");
    }

    final class Bridge {
        @JavascriptInterface public String state() {
            try {
                return new JSONObject().put("active", TunnelService.active).put("busy", TunnelService.busy)
                        .put("status", uiError.isEmpty() ? TunnelService.status : uiError)
                        .put("tunnelId", TunnelService.tunnelId).toString();
            } catch (Exception e) {
                return "{}";
            }
        }
        @JavascriptInterface public String list() {
            try {
                return TunnelStore.view(MainActivity.this).toString();
            } catch (Exception e) {
                return "{\"items\":[],\"selected\":\"\",\"autoOff\":false,\"error\":" + JSONObject.quote(String.valueOf(e.getMessage())) + "}";
            }
        }
        @JavascriptInterface public String add(String name, String key) {
            return attempt(() -> TunnelStore.add(MainActivity.this, name, key));
        }
        @JavascriptInterface public String rename(String id, String name) {
            return attempt(() -> TunnelStore.rename(MainActivity.this, id, name));
        }
        @JavascriptInterface public String remove(String id) {
            return attempt(() -> {
                if (id.equals(TunnelService.tunnelId)) requireIdle();
                TunnelStore.remove(MainActivity.this, id);
            });
        }
        @JavascriptInterface public String select(String id) {
            return attempt(() -> { requireIdle(); TunnelStore.select(MainActivity.this, id); });
        }
        @JavascriptInterface public String setAutoOff(boolean on) {
            return attempt(() -> { requireIdle(); TunnelStore.setAutoOff(MainActivity.this, on); });
        }
        @JavascriptInterface public void connect() {
            runOnUiThread(() -> {
                uiError = "";
                if (TunnelService.active || TunnelService.busy) return;
                try {
                    if (TunnelStore.selected(MainActivity.this) == null) throw new Exception("Сначала добавьте туннель.");
                    Intent consent = VpnService.prepare(MainActivity.this);
                    if (consent != null) startActivityForResult(consent, VPN_CONSENT);
                    else launch();
                } catch (Exception e) {
                    uiError = e.getMessage() == null ? "Не удалось запустить VPN." : e.getMessage();
                }
            });
        }
        @JavascriptInterface public void disconnect() {
            runOnUiThread(() -> {
                uiError = "";
                TunnelService s = TunnelService.instance;
                if (s != null) { s.stopTunnel("Отключено"); return; }
                TunnelService.active = false;
                TunnelService.busy = false;
                TunnelService.tunnelId = "";
                TunnelService.status = "Отключено";
            });
        }
    }

    private boolean canScheduleExact() {
        return Build.VERSION.SDK_INT < 31 || getSystemService(AlarmManager.class).canScheduleExactAlarms();
    }

    private void launch() {
        try {
            JSONObject t = TunnelStore.selected(this);
            if (t == null) { uiError = "Сначала добавьте туннель."; return; }
            boolean autoOff = TunnelStore.autoOff(this);
            if (autoOff && !canScheduleExact()) {
                uiError = "Разрешите точные будильники для отключения в 01:00 UTC";
                startActivityForResult(new Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                        Uri.parse("package:" + getPackageName())), EXACT_ALARM);
                return;
            }
            uiError = "";
            if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission("android.permission.POST_NOTIFICATIONS") != 0)
                requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, NOTIFICATIONS);
            TunnelService.busy = true;
            TunnelService.tunnelId = t.getString("id");
            TunnelService.status = "Подключение…";
            startForegroundService(new Intent(this, TunnelService.class).putExtra("id", t.getString("id"))
                    .putExtra("name", t.getString("name")).putExtra("key", t.getString("key")).putExtra("autoOff", autoOff));
        } catch (Exception e) {
            TunnelService.busy = false;
            TunnelService.tunnelId = "";
            uiError = "Не удалось запустить VPN.";
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == EXACT_ALARM) {
            if (canScheduleExact()) launch();
            else uiError = "Без разрешения точных будильников автоотключение не работает. Разрешите их или выключите автоотключение.";
        }
        if (request == VPN_CONSENT) {
            if (result == RESULT_OK) launch();
            else uiError = "Разрешение VPN не предоставлено.";
        }
    }

    @Override public void onDestroy() {
        web.removeJavascriptInterface("App");
        web.destroy();
        super.onDestroy();
    }
}
