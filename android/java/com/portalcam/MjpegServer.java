package com.portalcam;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class MjpegServer {
    private static final long FRAME_MAX_AGE_MS = 1500;
    private static final Pattern SETTING = Pattern.compile("/controls/([a-zA-Z]{1,20})/(-?[0-9]{1,5})");
    private final ThreadPoolExecutor workers = new ThreadPoolExecutor(
            2, 2, 0, TimeUnit.SECONDS, new ArrayBlockingQueue<>(2));
    private final FrameHolder frames;
    private final byte[] authorization;
    private final byte[] viewer;
    private final Controls controls;
    private final AtomicLong served = new AtomicLong();
    private final ServerSocket listener;
    private volatile long lastAccepted = now();

    interface Controls {
        String read();
        boolean set(String name, int value);
    }

    MjpegServer(int port, FrameHolder frames, String token, byte[] viewer, Controls controls) throws IOException {
        this.frames = frames;
        authorization = ascii("Bearer " + token);
        this.viewer = viewer;
        this.controls = controls;
        listener = new ServerSocket();
        try {
            listener.setReuseAddress(true);
            listener.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), port));
        } catch (IOException e) {
            listener.close();
            throw e;
        }
        new Thread(this::accept, "portal-webcam-listener").start();
    }

    boolean expired() {
        long lease = served.get() == 0 ? 35000 : 15000;
        return now() - lastAccepted > lease;
    }

    void stop() {
        try {
            listener.close();
        } catch (IOException ignored) {
        }
        workers.shutdown();
    }

    private void accept() {
        while (!listener.isClosed()) {
            try {
                Socket client = listener.accept();
                try {
                    workers.execute(() -> respond(client));
                } catch (RejectedExecutionException e) {
                    client.close();
                }
            } catch (IOException ignored) {
                if (!listener.isClosed()) stop();
            }
        }
    }

    private void respond(Socket client) {
        try (Socket socket = client) {
            socket.setSoTimeout(750);
            socket.setTcpNoDelay(true);
            BufferedInputStream input = new BufferedInputStream(socket.getInputStream());
            String request = readLine(input);
            String[] parts = request == null ? new String[0] : request.split(" ");
            OutputStream output = new BufferedOutputStream(socket.getOutputStream());
            String path = parts.length == 3 ? parts[1] : "";
            boolean frameRequest = "/frame.jpg".equals(path);
            boolean statusRequest = "/status".equals(path);
            boolean get = parts.length == 3 && "GET".equals(parts[0]);
            boolean put = parts.length == 3 && "PUT".equals(parts[0]);
            if (!get && !put) {
                reply(output, "404 Not Found", null, false);
                return;
            }
            boolean authorized = false;
            for (int count = 0; count < 32; count++) {
                String header = readLine(input);
                if (header == null) return;
                if (header.isEmpty()) {
                    if (get && "/viewer".equals(path)) {
                        output.write(ascii("HTTP/1.0 200 OK\r\nConnection: close\r\n"
                                + "Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n"
                                + "Referrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\n"
                                + "Content-Length: " + viewer.length + "\r\n\r\n"));
                        output.write(viewer);
                        output.flush();
                    } else if (get && authorized && (frameRequest || statusRequest)) {
                        Frame frame = frames.latest;
                        if (frame == null || now() - frame.time > FRAME_MAX_AGE_MS) {
                            reply(output, "503 Service Unavailable", null, false);
                        } else if (frameRequest) {
                            reply(output, "200 OK", frame, true);
                            lastAccepted = now();
                            served.incrementAndGet();
                        } else {
                            reply(output, "200 OK", frame, false);
                        }
                    } else if (authorized && get && "/controls".equals(path)) {
                        replyControls(output);
                    } else if (authorized && put) {
                        Matcher match = SETTING.matcher(path);
                        if (match.matches() && controls.set(match.group(1), Integer.parseInt(match.group(2)))) {
                            replyControls(output);
                        } else {
                            reply(output, "422 Unprocessable Entity", null, false);
                        }
                    } else {
                        reply(output, "404 Not Found", null, false);
                    }
                    return;
                }
                if (header.regionMatches(true, 0, "Authorization:", 0, 14)) {
                    authorized = MessageDigest.isEqual(authorization, ascii(header.substring(14).trim()));
                }
            }
        } catch (IOException ignored) {
            // A timed-out client or a USB disconnect is routine.
        }
    }

    private void replyControls(OutputStream output) throws IOException {
        byte[] json = ascii(controls.read());
        output.write(ascii("HTTP/1.0 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\n"
                + "X-Content-Type-Options: nosniff\r\nContent-Type: application/json\r\n"
                + "Content-Length: " + json.length + "\r\n\r\n"));
        output.write(json);
        output.flush();
    }

    private static String readLine(BufferedInputStream input) throws IOException {
        byte[] line = new byte[4096];
        for (int i = 0; i < line.length; i++) {
            int value = input.read();
            if (value == -1) return null;
            if (value == '\n') {
                int length = i > 0 && line[i - 1] == '\r' ? i - 1 : i;
                return new String(line, 0, length, StandardCharsets.US_ASCII);
            }
            line[i] = (byte) value;
        }
        return null;
    }

    private void reply(OutputStream output, String status, Frame frame, boolean sendImage) throws IOException {
        int length = sendImage ? frame.jpeg.length : 0;
        String metadata = frame == null ? "" :
                "X-Frame-Sequence: " + frame.sequence + "\r\nX-Frames-Served: " + served.get() + "\r\n";
        if (sendImage) metadata += "Content-Type: image/jpeg\r\n";
        output.write(ascii("HTTP/1.0 " + status + "\r\nConnection: close\r\n"
                + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
                + metadata + "Content-Length: " + length + "\r\n\r\n"));
        if (sendImage) output.write(frame.jpeg);
        output.flush();
    }

    private static byte[] ascii(String text) {
        return text.getBytes(StandardCharsets.US_ASCII);
    }

    private static long now() {
        return TimeUnit.NANOSECONDS.toMillis(System.nanoTime());
    }

    static final class FrameHolder {
        private volatile Frame latest;
        private long nextSequence;

        void put(byte[] jpeg) {
            latest = new Frame(jpeg, ++nextSequence, now());
        }

        void clear() {
            latest = null;
        }
    }

    private static final class Frame {
        final byte[] jpeg;
        final long sequence;
        final long time;

        Frame(byte[] jpeg, long sequence, long time) {
            this.jpeg = jpeg;
            this.sequence = sequence;
            this.time = time;
        }
    }
}
