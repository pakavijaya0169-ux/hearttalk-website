package com.hearttalk.app;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.util.Log;

import androidx.core.app.NotificationCompat;

import org.json.JSONObject;

import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

public class HeartTalkCallService extends Service {
    private static final String TAG = "HeartTalkCallService";
    private static final String CHANNEL_ID = "hearttalk_active_calls";
    private static final int NOTIFICATION_ID = 7401;
    private static final String ACTION_UPDATE_AUTH = "com.hearttalk.app.UPDATE_CALL_AUTH";
    private static final Pattern UUID_PATTERN = Pattern.compile(
            "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
    );
    private static final String TRUSTED_SUPABASE_URL =
            "https://dognojmymhlaewrjqswz.supabase.co";

    private static volatile HeartTalkCallService runningInstance;
    private PowerManager.WakeLock callWakeLock;
    private ScheduledExecutorService heartbeatExecutor;
    private volatile String callId;
    private volatile String accessToken;
    private volatile String supabaseUrl;
    private volatile String publishableKey;
    private volatile boolean videoCall;

    public static void start(
            Context context,
            boolean video,
            String callId,
            String accessToken,
            String supabaseUrl,
            String publishableKey
    ) {
        Intent intent = new Intent(context, HeartTalkCallService.class);
        intent.putExtra("video", video);
        intent.putExtra("call_id", callId);
        intent.putExtra("access_token", accessToken);
        intent.putExtra("supabase_url", supabaseUrl);
        intent.putExtra("publishable_key", publishableKey);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.startForegroundService(intent);
        } else {
            context.startService(intent);
        }
    }

    public static void updateAuth(String accessToken) {
        if (accessToken == null || accessToken.length() < 100 || accessToken.length() > 8192) return;
        HeartTalkCallService service = runningInstance;
        if (service != null) {
            // Keep refreshed session material in memory only; do not restart the FGS
            // from a background WebView timer.
            service.accessToken = accessToken;
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        runningInstance = this;
        createNotificationChannel();
        PowerManager powerManager = getSystemService(PowerManager.class);
        if (powerManager != null) {
            callWakeLock = powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "HeartTalk:ActiveCall"
            );
            callWakeLock.setReferenceCounted(false);
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_UPDATE_AUTH.equals(intent.getAction())) {
            String refreshedToken = intent.getStringExtra("access_token");
            if (refreshedToken != null
                    && refreshedToken.length() >= 100
                    && refreshedToken.length() <= 8192) {
                accessToken = refreshedToken;
            }
            return START_NOT_STICKY;
        }

        videoCall = intent != null && intent.getBooleanExtra("video", false);
        String newCallId = intent == null ? null : intent.getStringExtra("call_id");
        String newToken = intent == null ? null : intent.getStringExtra("access_token");
        String newSupabaseUrl = intent == null ? null : intent.getStringExtra("supabase_url");
        String newPublishableKey = intent == null ? null : intent.getStringExtra("publishable_key");

        if (newCallId != null && UUID_PATTERN.matcher(newCallId).matches()) {
            callId = newCallId;
        }
        if (newToken != null && newToken.length() >= 100 && newToken.length() <= 8192) {
            accessToken = newToken;
        }
        if (TRUSTED_SUPABASE_URL.equals(newSupabaseUrl)) {
            supabaseUrl = newSupabaseUrl;
        }
        if (newPublishableKey != null
                && newPublishableKey.startsWith("sb_publishable_")
                && newPublishableKey.length() <= 300) {
            publishableKey = newPublishableKey;
        }

        Notification notification = buildNotification(videoCall);
        if (callWakeLock != null && !callWakeLock.isHeld()) {
            callWakeLock.acquire();
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            int type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE;
            if (videoCall) type |= ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA;
            startForeground(NOTIFICATION_ID, notification, type);
        } else {
            startForeground(NOTIFICATION_ID, notification);
        }
        startHeartbeatWorker();
        return START_NOT_STICKY;
    }

    private synchronized void startHeartbeatWorker() {
        if (heartbeatExecutor != null && !heartbeatExecutor.isShutdown()) return;
        heartbeatExecutor = Executors.newSingleThreadScheduledExecutor(r -> {
            Thread thread = new Thread(r, "HeartTalkCallHeartbeat");
            thread.setDaemon(true);
            return thread;
        });
        heartbeatExecutor.scheduleWithFixedDelay(
                this::sendPresenceHeartbeat,
                5,
                15,
                TimeUnit.SECONDS
        );
    }

    private void sendPresenceHeartbeat() {
        final String activeCall = callId;
        final String token = accessToken;
        final String baseUrl = supabaseUrl;
        final String apiKey = publishableKey;
        if (activeCall == null
                || token == null
                || baseUrl == null
                || apiKey == null
                || !UUID_PATTERN.matcher(activeCall).matches()) {
            return;
        }

        HttpURLConnection connection = null;
        try {
            URL url = new URL(baseUrl + "/rest/v1/rpc/hearttalk_touch_call");
            connection = (HttpURLConnection) url.openConnection();
            connection.setRequestMethod("POST");
            connection.setConnectTimeout(8000);
            connection.setReadTimeout(8000);
            connection.setDoOutput(true);
            connection.setRequestProperty("Content-Type", "application/json");
            connection.setRequestProperty("Accept", "application/json");
            connection.setRequestProperty("apikey", apiKey);
            connection.setRequestProperty("Authorization", "Bearer " + token);

            JSONObject body = new JSONObject();
            body.put("target_call_id", activeCall);
            byte[] payload = body.toString().getBytes(StandardCharsets.UTF_8);
            connection.setFixedLengthStreamingMode(payload.length);
            try (OutputStream output = connection.getOutputStream()) {
                output.write(payload);
                output.flush();
            }

            int status = connection.getResponseCode();
            if (status == HttpURLConnection.HTTP_UNAUTHORIZED) {
                // The JS bridge refreshes the access token while the WebView is active.
                // Never log the token or request body.
                Log.w(TAG, "Call heartbeat requires a refreshed session (HTTP 401).");
            } else if (status >= 500) {
                Log.w(TAG, "Call heartbeat service temporarily unavailable (HTTP " + status + ").");
            }
        } catch (Exception error) {
            // Do not print exception messages: some HTTP exceptions can contain request details.
            Log.w(TAG, "Call heartbeat could not be sent (" + error.getClass().getSimpleName() + ").");
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    private Notification buildNotification(boolean video) {
        Intent openIntent = new Intent(this, MainActivity.class);
        openIntent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent pendingIntent = PendingIntent.getActivity(
                this, 7402, openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE
        );
        String text = video
                ? "Video call is active · Tap to return"
                : "Voice call is active · Tap to return";
        return new NotificationCompat.Builder(this, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("HeartTalk call in progress")
                .setContentText(text)
                .setCategory(NotificationCompat.CATEGORY_CALL)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(pendingIntent)
                .build();
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(
                    CHANNEL_ID, "Ongoing HeartTalk calls", NotificationManager.IMPORTANCE_LOW
            );
            channel.setDescription("Shows while a HeartTalk audio or video call is active.");
            channel.setSound(null, null);
            channel.enableVibration(false);
            NotificationManager manager = getSystemService(NotificationManager.class);
            if (manager != null) manager.createNotificationChannel(channel);
        }
    }

    @Override
    public void onDestroy() {
        if (heartbeatExecutor != null) {
            heartbeatExecutor.shutdownNow();
            heartbeatExecutor = null;
        }
        // Clear session material from service memory when the call ends.
        accessToken = null;
        callId = null;
        supabaseUrl = null;
        publishableKey = null;
        if (runningInstance == this) runningInstance = null;
        if (callWakeLock != null && callWakeLock.isHeld()) callWakeLock.release();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE);
        else stopForeground(true);
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
