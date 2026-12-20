import com.sun.management.OperatingSystemMXBean;
import java.lang.management.ManagementFactory;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Locale;
import java.util.concurrent.locks.LockSupport;
import org.lwjgl.BufferUtils;
import org.lwjgl.opengl.GL;
import static org.lwjgl.glfw.GLFW.*;
import static org.lwjgl.opengl.GL11.*;

public final class RenderAllocationProbe {
    private static final int FRAME_COUNT = 480;
    private static final int CHUNK_SIZE = 256 * 1024;
    private static final byte[][] scene = new byte[384][];
    private static final byte[][] updates = new byte[192][];

    public static void main(String[] args) {
        OperatingSystemMXBean os = ManagementFactory.getPlatformMXBean(OperatingSystemMXBean.class);
        for (int i = 0; i < scene.length; i++) scene[i] = pageBlock(i);
        if (!glfwInit()) throw new IllegalStateException("GLFW initialization failed");
        long window = 0;
        try {
            glfwWindowHint(GLFW_FOCUSED, GLFW_FALSE);
            glfwWindowHint(GLFW_FOCUS_ON_SHOW, GLFW_FALSE);
            window = glfwCreateWindow(640, 360, "MacBottle allocation and graphics probe", 0, 0);
            if (window == 0) throw new IllegalStateException("GLFW window creation failed");
            glfwMakeContextCurrent(window);
            GL.createCapabilities();
            glfwSwapInterval(1);
            ByteBuffer pixel = BufferUtils.createByteBuffer(4);
            long[] intervals = new long[FRAME_COUNT];
            long[] work = new long[FRAME_COUNT];
            long cpu = 0;
            long checksum = 0;
            for (int frame = -120; frame < FRAME_COUNT; frame++) {
                if (frame == 0) cpu = os.getProcessCpuTime();
                long start = System.nanoTime();
                for (int i = 0; i < 4; i++) {
                    int index = ((frame + 120) * 4 + i) % updates.length;
                    updates[index] = pageBlock(frame + i);
                    checksum += scene[(frame + 120 + i) % scene.length][4096] + updates[index][4096];
                }
                int red = frame & 1;
                glClearColor(red, 1 - red, 0, 1);
                glClear(GL_COLOR_BUFFER_BIT);
                if (frame % 60 == 0) {
                    glReadPixels(1, 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
                    if (glGetError() != GL_NO_ERROR || Byte.toUnsignedInt(pixel.get(0)) != 255 * red
                        || Byte.toUnsignedInt(pixel.get(1)) != 255 * (1 - red)) {
                        throw new IllegalStateException("Unexpected pixel at frame " + frame);
                    }
                }
                glfwSwapBuffers(window);
                glfwPollEvents();
                if (glfwWindowShouldClose(window)) throw new IllegalStateException("Probe window was closed");
                long now = System.nanoTime();
                if (frame >= 0) work[frame] = now - start;
                long deadline = start + 8_333_333;
                while (now < deadline) {
                    LockSupport.parkNanos(deadline - now);
                    now = System.nanoTime();
                }
                if (frame >= 0) intervals[frame] = now - start;
            }
            double cpuMs = (os.getProcessCpuTime() - cpu) / 1e6;
            long elapsed = Arrays.stream(intervals).sum();
            int slow = (int) Arrays.stream(intervals).filter(t -> t > 16_700_000).count();
            Arrays.sort(intervals);
            Arrays.sort(work);
            System.out.printf(Locale.ROOT,
                "frames=%d check=%d cpuMs=%.3f wallMs=%.3f fps=%.3f p95Ms=%.3f p99Ms=%.3f maxMs=%.3f workP99Ms=%.3f slow=%d%n",
                FRAME_COUNT, checksum, cpuMs, elapsed / 1e6, FRAME_COUNT * 1e9 / elapsed,
                intervals[(FRAME_COUNT * 95 + 99) / 100 - 1] / 1e6, intervals[(FRAME_COUNT * 99 + 99) / 100 - 1] / 1e6,
                intervals[FRAME_COUNT - 1] / 1e6, work[(FRAME_COUNT * 99 + 99) / 100 - 1] / 1e6, slow);
        } finally {
            if (window != 0) glfwDestroyWindow(window);
            glfwTerminate();
        }
    }

    private static byte[] pageBlock(int seed) {
        byte[] chunk = new byte[CHUNK_SIZE];
        for (int i = 0; i < chunk.length; i += 4096) chunk[i] = (byte) (seed + i / 4096);
        return chunk;
    }
}
