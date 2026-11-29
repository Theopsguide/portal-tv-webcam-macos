package com.portalcam;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.ResultReceiver;
import android.view.Gravity;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.TextView;

public final class MainActivity extends Activity implements SurfaceHolder.Callback {
    private String token;
    private SurfaceHolder preview;
    private boolean resumed;
    private boolean capturing;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        token = getIntent().getStringExtra("token");
        if (token == null || !token.matches("[0-9a-f]{64}")) {
            finish();
            return;
        }

        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        setTurnScreenOn(true);
        FrameLayout content = new FrameLayout(this);
        SurfaceView view = new SurfaceView(this);
        view.getHolder().setFixedSize(CameraService.WIDTH, CameraService.HEIGHT);
        view.getHolder().addCallback(this);
        content.addView(view, new FrameLayout.LayoutParams(-1, -1));
        TextView instructions = new TextView(this);
        instructions.setGravity(Gravity.CENTER);
        instructions.setTextSize(20);
        instructions.setTextColor(Color.WHITE);
        instructions.setBackgroundColor(0xA0000000);
        instructions.setText("Portal Webcam  •  Stop from your Mac or press Back");
        content.addView(instructions, new FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM));
        setContentView(content);
    }

    private void startCapture() {
        if (capturing || !resumed || preview == null || !preview.getSurface().isValid()) return;
        Intent capture = new Intent(this, CameraService.class).putExtra("token", token);
        capture.putExtra("preview", preview.getSurface());
        capture.putExtra("onCaptureStopped", new ResultReceiver(new Handler(Looper.getMainLooper())) {
            @Override
            protected void onReceiveResult(int resultCode, Bundle resultData) {
                finish();
            }
        });
        startForegroundService(capture);
        capturing = true;
    }

    @Override
    protected void onResume() {
        super.onResume();
        resumed = true;
        startCapture();
    }

    @Override
    protected void onPause() {
        resumed = false;
        super.onPause();
    }

    @Override
    protected void onStop() {
        super.onStop();
        stopCapture();
    }

    @Override
    public void surfaceCreated(SurfaceHolder holder) {
        preview = holder;
        startCapture();
    }

    @Override
    public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) { }

    @Override
    public void surfaceDestroyed(SurfaceHolder holder) {
        preview = null;
        if (capturing) stopCapture();
    }

    private void stopCapture() {
        if (capturing) {
            capturing = false;
            stopService(new Intent(this, CameraService.class));
        }
        if (!isFinishing()) finish();
    }
}
