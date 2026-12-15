package dev.simple.tunnel;
import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.net.VpnService;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import shadowsocks.Client;
import shadowsocks.Config;
import shadowsocks.Shadowsocks;
import tun2socks.Tun2socks;
import tun2socks.Tunnel;

public class TunnelService extends VpnService {
    static volatile TunnelService instance;
    static volatile boolean active = false, busy = false;
    static volatile String status = "Отключено", tunnelId = "";

    private final Handler timer = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private ParcelFileDescriptor tun;
    private Tunnel tunnel;
    private PendingIntent cutoffIntent;
    private String name = "VPN";
    private long deadline;              // 0: автоотключение выключено
    private boolean started = false, destroyed = false;
    // Номер попытки. Отмена или новое подключение делают прежнюю попытку недействительной,
    // иначе она могла бы поднять уже не тот туннель.
    private int attempt = 0;

    private final Runnable watchdog = new Runnable() {
        public void run() {
            if (destroyed || deadline == 0) return;
            if (System.currentTimeMillis() >= deadline) { expire(deadline); return; }
            timer.postDelayed(this, 1000);
        }
    };

    private void scheduleCutoff() {
        deadline = DailyCutoff.next(System.currentTimeMillis());
        cutoffIntent = PendingIntent.getBroadcast(this, 9,
                new Intent(this, DailyDisconnectReceiver.class).putExtra("deadline", deadline),
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        getSystemService(AlarmManager.class).setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, deadline, cutoffIntent);
        timer.post(watchdog);
    }

    synchronized void expire(long expected) {
        if (destroyed || expected == 0 || expected != deadline) return;
        stopTunnel("Отключено по расписанию · 01:00 UTC");
    }

    // stopService/stopSelf не останавливают VpnService, пока система держит его привязанным к открытому
    // туннелю: сначала закрываем туннель и таймеры, затем снимаем foreground и останавливаем службу.
    synchronized void stopTunnel(String reason) {
        attempt++;
        started = false;
        status = reason;
        timer.removeCallbacksAndMessages(null);
        if (cutoffIntent != null) { getSystemService(AlarmManager.class).cancel(cutoffIntent); cutoffIntent = null; }
        deadline = 0;
        closeTunnel();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    @Override public void onCreate() {
        super.onCreate();
        instance = this;
        go.Seq.setContext(getApplicationContext());
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel("vpn", "VPN", NotificationManager.IMPORTANCE_LOW));
    }

    private Notification notification(String text) {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        PendingIntent stop = PendingIntent.getService(this, 1, new Intent(this, TunnelService.class).setAction("stop"), PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this, "vpn").setSmallIcon(android.R.drawable.ic_lock_lock)
                .setContentTitle(name).setContentText(text).setContentIntent(open).setOngoing(true)
                .addAction(new Notification.Action.Builder(null, "Отключить", stop).build()).build();
    }

    @Override public synchronized int onStartCommand(Intent i, int flags, int id) {
        if (i == null || "stop".equals(i.getAction())) { stopTunnel("Отключено"); return START_NOT_STICKY; }
        if (started) { startForeground(1, notification(status)); return START_NOT_STICKY; }
        String key = i.getStringExtra("key");
        if (i.getStringExtra("name") != null) name = i.getStringExtra("name");
        startForeground(1, notification("Подключение…"));
        if (key == null) { stopTunnel("Откройте приложение и выберите туннель."); return START_NOT_STICKY; }
        started = true;
        busy = true;
        tunnelId = String.valueOf(i.getStringExtra("id"));
        status = "Проверка сервера…";
        if (i.getBooleanExtra("autoOff", false)) {
            try {
                scheduleCutoff();
            } catch (SecurityException e) {
                stopTunnel("Разрешите точные будильники для отключения в 01:00 UTC");
                return START_NOT_STICKY;
            }
        }
        int current = ++attempt;
        worker.execute(() -> connect(key, current));
        return START_NOT_STICKY;
    }

    private void connect(String key, int current) {
        try {
            AccessKey k = AccessKey.parse(key);
            Config cfg = new Config();
            cfg.setHost(k.host);
            cfg.setPort(k.port);
            cfg.setCipherName(k.method);
            cfg.setPassword(k.password);
            cfg.setPrefix(k.prefix.getBytes(StandardCharsets.UTF_8));
            Client client = Shadowsocks.newClient(cfg);
            long code = Shadowsocks.checkConnectivity(client);
            if (code != Shadowsocks.NoError && code != Shadowsocks.UDPConnectivity)
                throw new Exception("Сервер недоступен или ключ неверный.");
            synchronized (this) {
                if (destroyed || current != attempt) return;
                if (deadline != 0 && System.currentTimeMillis() >= deadline) { expire(deadline); return; }
                Builder b = new Builder().setSession(name).setMtu(1500).addAddress("10.111.0.1", 24)
                        .addRoute("0.0.0.0", 0).addDnsServer("1.1.1.1");
                b.addDisallowedApplication(getPackageName());
                tun = b.establish();
                if (tun == null) throw new Exception("Разрешение VPN отозвано.");
                tunnel = Tun2socks.connectShadowsocksTunnel(tun.getFd(), client, code == Shadowsocks.NoError);
                active = true;
                busy = false;
                status = "Подключено";
                getSystemService(NotificationManager.class).notify(1, notification(status));
            }
        } catch (Exception e) {
            synchronized (this) {
                if (destroyed || current != attempt) return;
                String m = e.getMessage();
                stopTunnel(m != null && (m.startsWith("Сервер") || m.startsWith("Разрешение")) ? m
                        : "Не удалось подключиться. Проверьте ключ и интернет.");
            }
        }
    }

    private synchronized void closeTunnel() {
        if (tunnel != null) { tunnel.disconnect(); tunnel = null; }
        if (tun != null) { try { tun.close(); } catch (Exception ignored) { } tun = null; }
        active = false;
        busy = false;
        tunnelId = "";
    }

    @Override public void onRevoke() { stopTunnel("Разрешение VPN отозвано"); }

    @Override public synchronized void onDestroy() {
        destroyed = true;
        // Новая служба могла стартовать раньше, чем система уничтожила эту.
        if (instance == this) instance = null;
        timer.removeCallbacksAndMessages(null);
        if (cutoffIntent != null) getSystemService(AlarmManager.class).cancel(cutoffIntent);
        closeTunnel();
        if (status.equals("Подключено") || status.contains("…")) status = "Отключено";
        worker.shutdownNow();
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}
