import com.sun.management.OperatingSystemMXBean;
import java.lang.management.ManagementFactory;
import java.util.Arrays;
import java.util.Locale;
import java.util.concurrent.locks.LockSupport;

public final class JvmIdleHeapProbe {
    private static final int MIB = 1024 * 1024;
    private static final int BLOCK_BYTES = MIB / 2;
    private static final int FRAMES = 300;
    private static final long FRAME_NANOS = 8_333_333;
    private static final OperatingSystemMXBean OS = ManagementFactory.getPlatformMXBean(OperatingSystemMXBean.class);
    private static final Runtime VM = Runtime.getRuntime();
    private static volatile int checksum;

    public static void main(String[] args) throws InterruptedException {
        byte[][] assets = new byte[960][];
        for (int i = 0; i < assets.length; i++) assets[i] = allocatePages(i);
        for (byte[] asset : assets) checksum += asset[4096];
        printMemory("loaded");

        Arrays.fill(assets, 128, assets.length, null);
        runFrames("active");
        printMemory("idle-start");
        Thread.sleep(12_000);
        printMemory("idle-end");
        runFrames("resumed");

        for (int i = 0; i < 128; i++) checksum += assets[i][0];
        printMemory("end");
        System.out.println("check=" + checksum);
    }

    private static byte[] allocatePages(int seed) {
        byte[] buffer = new byte[BLOCK_BYTES];
        for (int i = 0; i < buffer.length; i += 4096) buffer[i] = (byte) (seed + i / 4096);
        return buffer;
    }

    private static void runFrames(String phase) {
        byte[][] ring = new byte[64][];
        long[] intervals = new long[FRAMES];
        long now = System.nanoTime();
        long cpuStart = OS.getProcessCpuTime();
        for (int frame = 0; frame < FRAMES; frame++) {
            long start = now;
            long deadline = start + FRAME_NANOS;
            int slot = frame % ring.length;
            ring[slot] = allocatePages(frame);
            checksum += ring[slot][4096];
            while ((now = System.nanoTime()) < deadline) LockSupport.parkNanos(deadline - now);
            intervals[frame] = now - start;
        }
        Arrays.sort(intervals);
        System.out.printf(Locale.ROOT, "%s p99=%.3f max=%.3f cpu=%.2f%n", phase,
            intervals[FRAMES * 99 / 100 - 1] / 1e6, intervals[FRAMES - 1] / 1e6,
            (OS.getProcessCpuTime() - cpuStart) / 1e6);
    }

    private static void printMemory(String phase) {
        long committed = VM.totalMemory();
        System.out.printf(Locale.ROOT, "%s committed=%d used=%d cpu=%.2f%n", phase, committed / MIB,
            (committed - VM.freeMemory()) / MIB, OS.getProcessCpuTime() / 1e6);
    }
}
