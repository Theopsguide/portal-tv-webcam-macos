package com.portalcam;

import java.awt.image.BufferedImage;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import javax.imageio.ImageIO;

public final class ServerSmoke {
    public static void main(String[] args) throws Exception {
        BufferedReader commands = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.US_ASCII));
        String token = commands.readLine();
        MjpegServer.FrameHolder frames = new MjpegServer.FrameHolder();
        CameraSettings settings = new CameraSettings();
        settings.configure(-3, 3, 0.5, new int[] {1, 5}, false);
        MjpegServer server = new MjpegServer(Integer.parseInt(args[0]), frames, token,
                "<html>Viewer</html>".getBytes(StandardCharsets.UTF_8), new MjpegServer.Controls() {
            @Override public synchronized String read() { return settings.json(); }
            @Override public synchronized boolean set(String name, int value) {
                if (!settings.valid(name, value)) return false;
                settings.set(name, value);
                return true;
            }
        });
        try {
            System.out.println("ready");
            int phase = 0;
            for (int line; (line = commands.read()) != -1;) {
                if (line == 'q') break;
                if (line == 'c') frames.clear();
                if (line != 'f') continue;
                BufferedImage image = new BufferedImage(1280, 720, BufferedImage.TYPE_INT_RGB);
                image.setRGB(++phase, 0, 0xffffff);
                ByteArrayOutputStream bytes = new ByteArrayOutputStream();
                ImageIO.write(image, "jpeg", bytes);
                frames.put(bytes.toByteArray());
            }
        } finally {
            server.stop();
        }
    }
}
