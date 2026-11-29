package com.portalcam;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.graphics.YuvImage;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.CaptureResult;
import android.hardware.camera2.TotalCaptureResult;
import android.hardware.camera2.params.Face;
import android.media.Image;
import android.media.ImageReader;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.PowerManager;
import android.os.ResultReceiver;
import android.os.SystemClock;
import android.util.Log;
import android.util.Range;
import android.util.Rational;
import android.view.Surface;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;

/**
 * Foreground service: opens the front camera via Camera2, JPEG-encodes each frame,
 * and hands them to the local server. MainActivity stays visible while the camera is in use.
 * Retry opening when the camera is temporarily unavailable during startup.
 */
public class CameraService extends Service {
    private static final String TAG = "PortalCam";
    private static final String CHANNEL_ID = "portalcam";
    private static final int NOTIF_ID = 1;

    static final int WIDTH = 1280;
    static final int HEIGHT = 720;
    private static final int JPEG_QUALITY = 80;
    private static final int PORT = 8080;
    private static final int MAX_OPEN_ATTEMPTS = 20;
    private static final long RETRY_DELAY_MS = 1500;

    private HandlerThread camThread;
    private Handler camHandler;
    private CameraManager cameraManager;
    private CameraDevice cameraDevice;
    private CameraCaptureSession captureSession;
    private ImageReader imageReader;
    private MjpegServer server;
    private MjpegServer.FrameHolder frames;
    private PowerManager.WakeLock wakeLock;
    private ResultReceiver onCaptureStopped;
    private Surface preview;
    private int openAttempts = 0;

    private volatile boolean stopping;
    private Rect sensorBounds;
    private Rect crop;
    private CaptureRequest.Builder request;
    private long lastCropUpdate;
    private long lastFaceSeen;
    private boolean trackFaces;
    private boolean fixedRate;
    private boolean exposureSupported;
    private boolean whiteBalanceSupported;
    private final CameraSettings settings = new CameraSettings();
    private volatile String settingsSnapshot = settings.json();

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String token = intent == null ? null : intent.getStringExtra("token");
        if (server != null) return START_NOT_STICKY;
        if (token == null || !token.matches("[0-9a-f]{64}")) {
            stopSelf();
            return START_NOT_STICKY;
        }
        onCaptureStopped = intent.getParcelableExtra("onCaptureStopped");
        preview = intent.getParcelableExtra("preview");
        startForegroundNotification();
        if (preview == null || !preview.isValid()) {
            Log.e(TAG, "The on-screen camera preview is unavailable");
            stopSelf();
            return START_NOT_STICKY;
        }
        frames = new MjpegServer.FrameHolder();
        try {
            server = new MjpegServer(PORT, frames, token, loadViewer(), new MjpegServer.Controls() {
                @Override public String read() { return settingsSnapshot; }
                @Override public boolean set(String name, int value) { return changeSetting(name, value); }
            });
        } catch (IOException e) {
            Log.e(TAG, "Could not start loopback listener", e);
            stopSelf();
            return START_NOT_STICKY;
        }
        PowerManager pm = (PowerManager) getSystemService(Context.POWER_SERVICE);
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "PortalCam::stream");
        wakeLock.acquire();
        camThread = new HandlerThread("camera");
        camThread.start();
        camHandler = new Handler(camThread.getLooper());
        camHandler.post(this::openCamera);
        camHandler.postDelayed(this::checkLease, 1000);
        return START_NOT_STICKY;
    }

    private byte[] loadViewer() throws IOException {
        try (InputStream input = getAssets().open("viewer.html")) {
            ByteArrayOutputStream result = new ByteArrayOutputStream();
            byte[] buffer = new byte[4096];
            for (int count; (count = input.read(buffer)) != -1;) {
                result.write(buffer, 0, count);
            }
            return result.toByteArray();
        }
    }

    private void checkLease() {
        if (stopping) return;
        if (server.expired()) {
            stopSelf();
        } else {
            camHandler.postDelayed(this::checkLease, 1000);
        }
    }

    private void openCamera() {
        if (stopping || !preview.isValid()) return;
        frames.clear();
        if (checkSelfPermission(android.Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            Log.e(TAG, "CAMERA permission not granted");
            return;
        }
        openAttempts++;
        // clean up any partial state from a previous attempt
        try { if (captureSession != null) { captureSession.close(); captureSession = null; } } catch (Exception ignored) {}
        try { if (cameraDevice != null) { cameraDevice.close(); cameraDevice = null; } } catch (Exception ignored) {}
        try { if (imageReader != null) { imageReader.close(); imageReader = null; } } catch (Exception ignored) {}

        cameraManager = (CameraManager) getSystemService(Context.CAMERA_SERVICE);
        try {
            String chosen = null;
            for (String id : cameraManager.getCameraIdList()) {
                CameraCharacteristics c = cameraManager.getCameraCharacteristics(id);
                Integer facing = c.get(CameraCharacteristics.LENS_FACING);
                if (facing != null && facing == CameraCharacteristics.LENS_FACING_FRONT) { chosen = id; break; }
                if (chosen == null) chosen = id;
            }
            if (chosen == null) { Log.e(TAG, "no camera found"); scheduleRetry(); return; }
            Log.i(TAG, "opening camera " + chosen + " at " + WIDTH + "x" + HEIGHT + " (attempt " + openAttempts + ")");

            CameraCharacteristics characteristics = cameraManager.getCameraCharacteristics(chosen);
            sensorBounds = characteristics.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE);
            Integer cropType = characteristics.get(CameraCharacteristics.SCALER_CROPPING_TYPE);
            int[] faceModes = characteristics.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_FACE_DETECT_MODES);
            trackFaces = sensorBounds != null && cropType != null
                    && cropType == CameraCharacteristics.SCALER_CROPPING_TYPE_FREEFORM
                    && faceModes != null
                    && Arrays.stream(faceModes).anyMatch(mode -> mode == CaptureRequest.STATISTICS_FACE_DETECT_MODE_SIMPLE);
            configureSettings(characteristics);
            Range<Integer>[] rates = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES);
            fixedRate = rates != null && Arrays.asList(rates).contains(new Range<>(30, 30));
            crop = null;
            lastFaceSeen = 0;
            Log.i(TAG, trackFaces ? "Camera2 face framing available" : "Using camera's default frame");
            imageReader = ImageReader.newInstance(WIDTH, HEIGHT, ImageFormat.YUV_420_888, 3);
            imageReader.setOnImageAvailableListener(this::onImage, camHandler);

            cameraManager.openCamera(chosen, stateCallback, camHandler);
        } catch (CameraAccessException | SecurityException e) {
            Log.e(TAG, "openCamera failed", e);
            scheduleRetry();
        }
    }

    private final Runnable retryCamera = this::openCamera;

    private void scheduleRetry() {
        if (stopping) return;
        frames.clear();
        camHandler.removeCallbacks(retryCamera);
        if (openAttempts >= MAX_OPEN_ATTEMPTS) {
            Log.e(TAG, "camera open: giving up after " + openAttempts + " attempts");
            return;
        }
        Log.i(TAG, "camera open: retrying in " + RETRY_DELAY_MS + "ms (after attempt " + openAttempts + ")");
        camHandler.postDelayed(retryCamera, RETRY_DELAY_MS);
    }

    private final CameraDevice.StateCallback stateCallback = new CameraDevice.StateCallback() {
        @Override public void onOpened(CameraDevice device) {
            if (stopping || imageReader == null || !preview.isValid()) {
                device.close();
                return;
            }
            cameraDevice = device;
            try {
                device.createCaptureSession(
                        Arrays.asList(preview, imageReader.getSurface()),
                        sessionCallback, camHandler);
            } catch (CameraAccessException | IllegalArgumentException e) {
                Log.e(TAG, "createCaptureSession failed", e);
                scheduleRetry();
            }
        }
        @Override public void onDisconnected(CameraDevice device) {
            Log.w(TAG, "camera disconnected");
            device.close();
            if (stopping || (cameraDevice != null && cameraDevice != device)) return;
            cameraDevice = null;
            scheduleRetry();
        }
        @Override public void onError(CameraDevice device, int error) {
            Log.e(TAG, "camera error " + error + " (attempt " + openAttempts + ")");
            device.close();
            if (stopping || (cameraDevice != null && cameraDevice != device)) return;
            cameraDevice = null;
            scheduleRetry();
        }
    };

    private final CameraCaptureSession.StateCallback sessionCallback = new CameraCaptureSession.StateCallback() {
        @Override public void onConfigured(CameraCaptureSession session) {
            if (stopping || cameraDevice == null || imageReader == null
                    || session.getDevice() != cameraDevice) {
                session.close();
                return;
            }
            captureSession = session;
            try {
                request = cameraDevice.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                request.addTarget(preview);
                request.addTarget(imageReader.getSurface());
                request.set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO);
                if (fixedRate) request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, new Range<>(30, 30));
                applyRequestSettings();
                try {
                    repeatCapture();
                } catch (IllegalArgumentException e) {
                    trackFaces = false;
                    settings.disableAutoFraming();
                    settingsSnapshot = settings.json();
                    request.set(CaptureRequest.STATISTICS_FACE_DETECT_MODE, null);
                    repeatCapture();
                }
                openAttempts = 0;
                Log.i(TAG, "repeating request started with on-screen preview and USB frame output");
            } catch (CameraAccessException e) {
                Log.e(TAG, "setRepeatingRequest failed", e);
                scheduleRetry();
            }
        }
        @Override public void onConfigureFailed(CameraCaptureSession session) {
            Log.e(TAG, "session configure failed");
            scheduleRetry();
        }
    };

    private void repeatCapture() throws CameraAccessException {
        captureSession.setRepeatingRequest(request.build(), settings.usesAutoFraming() ? trackingCallback : null, camHandler);
    }

    private void configureSettings(CameraCharacteristics characteristics) {
        List<CaptureRequest.Key<?>> keys = characteristics.getAvailableCaptureRequestKeys();
        Range<Integer> exposure = characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE);
        Rational step = characteristics.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP);
        exposureSupported = keys.contains(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION)
                && exposure != null && step != null && exposure.getLower() < exposure.getUpper();
        whiteBalanceSupported = keys.contains(CaptureRequest.CONTROL_AWB_MODE);
        int[] modes = characteristics.get(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES);
        int[] supportedModes = whiteBalanceSupported && modes != null
                ? Arrays.stream(modes).filter(mode -> mode >= 1 && mode <= 8).toArray() : new int[0];
        whiteBalanceSupported = supportedModes.length > 0;
        settings.configure(exposureSupported ? exposure.getLower() : 0,
                exposureSupported ? exposure.getUpper() : 0,
                exposureSupported ? step.doubleValue() : 0, supportedModes, trackFaces);
        settingsSnapshot = settings.json();
    }

    private void applyRequestSettings() {
        if (exposureSupported) request.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, settings.get("exposure"));
        if (whiteBalanceSupported) request.set(CaptureRequest.CONTROL_AWB_MODE, settings.get("whiteBalance"));
        if (trackFaces) request.set(CaptureRequest.STATISTICS_FACE_DETECT_MODE, settings.usesAutoFraming()
                ? CaptureRequest.STATISTICS_FACE_DETECT_MODE_SIMPLE : CaptureRequest.STATISTICS_FACE_DETECT_MODE_OFF);
    }

    private boolean changeSetting(String name, int value) {
        Handler handler = camHandler;
        if (handler == null || stopping) return false;
        FutureTask<Boolean> update = new FutureTask<>(() -> applySetting(name, value));
        if (!handler.post(update)) return false;
        try {
            return update.get(750, TimeUnit.MILLISECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } catch (ExecutionException | TimeoutException e) {
            Log.w(TAG, "Camera setting update did not complete", e);
        }
        update.cancel(false);
        return false;
    }

    private boolean applySetting(String name, int value) {
        if (stopping || !settings.valid(name, value)) return false;
        int previous = settings.get(name);
        if (previous == value) return true;
        boolean hardware = "exposure".equals(name) || "whiteBalance".equals(name) || "autoFrame".equals(name);
        if (hardware && (captureSession == null || request == null)) return false;
        settings.set(name, value);
        if (hardware) {
            try {
                applyRequestSettings();
                if ("autoFrame".equals(name)) request.set(CaptureRequest.SCALER_CROP_REGION, null);
                repeatCapture();
                if ("autoFrame".equals(name)) crop = null;
            } catch (CameraAccessException | IllegalArgumentException | IllegalStateException e) {
                settings.set(name, previous);
                applyRequestSettings();
                if ("autoFrame".equals(name)) request.set(CaptureRequest.SCALER_CROP_REGION, crop);
                Log.w(TAG, "Camera rejected setting " + name, e);
                return false;
            }
        }
        settingsSnapshot = settings.json();
        return true;
    }

    private final CameraCaptureSession.CaptureCallback trackingCallback = new CameraCaptureSession.CaptureCallback() {
        @Override
        public void onCaptureCompleted(CameraCaptureSession session, CaptureRequest current, TotalCaptureResult result) {
            long now = SystemClock.elapsedRealtime();
            if (stopping || !settings.usesAutoFraming() || session != captureSession || now - lastCropUpdate < 200) return;
            lastCropUpdate = now;
            Rect faces = new Rect();
            Face[] detected = result.get(CaptureResult.STATISTICS_FACES);
            if (detected != null) {
                for (Face face : detected) if (face.getScore() >= 60) faces.union(face.getBounds());
            }
            Rect target = sensorBounds;
            if (!faces.isEmpty()) {
                lastFaceSeen = now;
                float width = Math.max(sensorBounds.width() * 0.78f, faces.width() * 2.0f);
                float height = Math.max(sensorBounds.height() * 0.78f, faces.height() * 2.7f);
                float scale = Math.min(1, Math.max(width / sensorBounds.width(), height / sensorBounds.height()));
                int w = Math.round(sensorBounds.width() * scale);
                int h = Math.round(sensorBounds.height() * scale);
                int left = Math.max(sensorBounds.left, Math.min(sensorBounds.right - w, faces.centerX() - w / 2));
                int top = Math.max(sensorBounds.top, Math.min(sensorBounds.bottom - h, faces.centerY() - h / 3));
                target = new Rect(left, top, left + w, top + h);
            } else if (now - lastFaceSeen < 1500) {
                return;
            }
            Rect prior = crop == null ? sensorBounds : crop;
            Rect next = new Rect(ease(prior.left, target.left), ease(prior.top, target.top),
                    ease(prior.right, target.right), ease(prior.bottom, target.bottom));
            if (next.equals(prior)) return;
            crop = next;
            try {
                request.set(CaptureRequest.SCALER_CROP_REGION, crop);
                repeatCapture();
            } catch (CameraAccessException | IllegalArgumentException | IllegalStateException e) {
                Log.w(TAG, "Face crop unavailable; reverting to camera default");
                trackFaces = false;
                settings.disableAutoFraming();
                settingsSnapshot = settings.json();
                request.set(CaptureRequest.SCALER_CROP_REGION, null);
                request.set(CaptureRequest.STATISTICS_FACE_DETECT_MODE, null);
                try {
                    repeatCapture();
                } catch (CameraAccessException | IllegalArgumentException | IllegalStateException ignored) {
                    scheduleRetry();
                }
            }
        }
    };

    private static int ease(int from, int to) {
        return Math.abs(to - from) < 18 ? to : Math.round(from + (to - from) * 0.22f);
    }

    private void onImage(ImageReader reader) {
        if (stopping || reader != imageReader) return;
        Image image = null;
        try {
            image = reader.acquireLatestImage();
            if (image == null) return;
            byte[] nv21 = yuv420ToNv21(image);
            YuvImage yuv = new YuvImage(nv21, ImageFormat.NV21, image.getWidth(), image.getHeight(), null);
            ByteArrayOutputStream baos = new ByteArrayOutputStream(200 * 1024);
            if (yuv.compressToJpeg(new Rect(0, 0, image.getWidth(), image.getHeight()), JPEG_QUALITY, baos)) {
                frames.put(baos.toByteArray());
            }
        } catch (Exception e) {
            Log.w(TAG, "frame encode error: " + e);
        } finally {
            if (image != null) image.close();
        }
    }

    private static byte[] yuv420ToNv21(Image image) {
        int w = image.getWidth(), h = image.getHeight();
        Image.Plane[] p = image.getPlanes();
        ByteBuffer yBuf = p[0].getBuffer();
        ByteBuffer uBuf = p[1].getBuffer();
        ByteBuffer vBuf = p[2].getBuffer();
        int ySize = w * h;
        byte[] nv21 = new byte[ySize + ySize / 2];

        int yRowStride = p[0].getRowStride();
        if (yRowStride == w) {
            yBuf.get(nv21, 0, ySize);
        } else {
            for (int row = 0; row < h; row++) {
                yBuf.position(row * yRowStride);
                yBuf.get(nv21, row * w, w);
            }
        }

        int uvRowStride = p[1].getRowStride();
        int uvPixStride = p[1].getPixelStride();
        int chromaH = h / 2, chromaW = w / 2;
        int offset = ySize;
        for (int row = 0; row < chromaH; row++) {
            int rowStart = row * uvRowStride;
            for (int col = 0; col < chromaW; col++) {
                int uvPos = rowStart + col * uvPixStride;
                nv21[offset++] = vBuf.get(uvPos); // V
                nv21[offset++] = uBuf.get(uvPos); // U
            }
        }
        return nv21;
    }

    private void startForegroundNotification() {
        NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel ch = new NotificationChannel(CHANNEL_ID, "PortalCam", NotificationManager.IMPORTANCE_LOW);
            nm.createNotificationChannel(ch);
        }
        Notification.Builder nb = (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                ? new Notification.Builder(this, CHANNEL_ID)
                : new Notification.Builder(this);
        Notification n = nb.setContentTitle("PortalCam")
                .setContentText("Camera active over USB")
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setOngoing(true)
                .build();
        startForeground(NOTIF_ID, n);
    }

    @Override
    public void onDestroy() {
        stopping = true;
        if (server != null) server.stop();
        if (camHandler != null) {
            camHandler.removeCallbacksAndMessages(null);
            camHandler.post(() -> {
                if (captureSession != null) captureSession.close();
                if (cameraDevice != null) cameraDevice.close();
                if (imageReader != null) imageReader.close();
                if (preview != null) preview.release();
                camThread.quitSafely();
            });
        } else if (preview != null) {
            preview.release();
        }
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        if (onCaptureStopped != null) onCaptureStopped.send(0, null);
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
