import java.lang.ref.Reference;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Locale;
import org.lwjgl.BufferUtils;
import org.lwjgl.opengl.GL;
import static org.lwjgl.glfw.GLFW.*;
import static org.lwjgl.opengl.GL11.*;

public final class FrameWindowProbe {
    public static void main(String[] args) throws InterruptedException {
        boolean stress = Arrays.asList(args).contains("--stress");
        boolean startup = Arrays.asList(args).contains("--startup");
        boolean gcStall = Arrays.asList(args).contains("--gc-stall");
        Object[] live = gcStall ? new Object[2_000_000] : new Object[0];
        for (int i = 0; i < live.length; i++) live[i] = new Object();
        int frames = startup ? 1 : 120;
        if (!glfwInit()) throw new IllegalStateException("GLFW initialization failed");
        long window = 0;
        try {
            glfwWindowHint(GLFW_FOCUSED, GLFW_FALSE);
            glfwWindowHint(GLFW_FOCUS_ON_SHOW, GLFW_FALSE);
            window = glfwCreateWindow(192, 128, "MacBottle LWJGL probe", 0, 0);
            if (window == 0) throw new IllegalStateException("GLFW window creation failed");
            glfwMakeContextCurrent(window);
            GL.createCapabilities();
            glfwSwapInterval(1);
            ByteBuffer pixel = BufferUtils.createByteBuffer(4);
            int checksum = 0;
            for (int frame = 0; frame < frames; frame++) {
                long start = System.nanoTime();
                if (stress && (frame == 0 || frame == 118)) Thread.sleep(100);
                if (gcStall && frame == 118) {
                    Thread.sleep(85);
                    System.gc();
                }
                int red = frame % 2;
                glClearColor(red, 1 - red, 0, 1);
                glClear(GL_COLOR_BUFFER_BIT);
                glReadPixels(1, 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
                if (glGetError() != GL_NO_ERROR || Byte.toUnsignedInt(pixel.get(0)) != 255 * red
                    || Byte.toUnsignedInt(pixel.get(1)) != 255 * (1 - red)) {
                    throw new IllegalStateException("Unexpected pixel at frame " + frame);
                }
                checksum += Byte.toUnsignedInt(pixel.get(0));
                glfwSwapBuffers(window);
                glfwPollEvents();
                double milliseconds = (System.nanoTime() - start) / 1e6;
                System.out.printf(Locale.ROOT, "frametime=%.3f ms endUnixMs=%d%n",
                    milliseconds, System.currentTimeMillis());
                if (startup) System.out.println("firstFrame=ok");
                if (stress && frame == 1) writeLogNoise();
            }
            System.out.printf("arch=%s renderer=%s buffers=%d checksum=%d%n",
                System.getProperty("os.arch"), glGetString(GL_RENDERER), frames, checksum);
        } finally {
            Reference.reachabilityFence(live);
            if (window != 0) glfwDestroyWindow(window);
            glfwTerminate();
        }
    }

    private static void writeLogNoise() {
        byte[] bytes = new byte[8192];
        Arrays.fill(bytes, (byte) 'x');
        for (int block = 0; block < 1680; block++) System.out.write(bytes, 0, bytes.length);
        System.out.println();
    }
}
