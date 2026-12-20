import java.lang.management.ManagementFactory;
import java.nio.ByteBuffer;
import java.util.Arrays;

public final class JvmFrameProbe {
    private static final int MIB = 1024 * 1024;

    public static void main(String[] args) {
        if (args.length > 0 && args[0].equals("direct")) {
            ByteBuffer buffer = ByteBuffer.allocateDirect(300 * MIB);
            buffer.put(buffer.capacity() - 1, (byte) 37);
            System.out.println("directMiB=300 check=" + buffer.get(buffer.capacity() - 1));
            return;
        }
        Runtime runtime = Runtime.getRuntime();
        com.sun.management.OperatingSystemMXBean os =
            ManagementFactory.getPlatformMXBean(com.sun.management.OperatingSystemMXBean.class);
        int frames = 2400;
        byte[][] retained = new byte[192][];
        long[] times = new long[frames];
        long checksum = 0;
        long initialMiB = runtime.totalMemory() / MIB;
        long cpuStart = os.getProcessCpuTime();
        long start = System.nanoTime();
        for (int frame = -400; frame < frames; frame++) {
            long tick = System.nanoTime();
            int index = (frame + 400) % retained.length;
            byte[] chunk = new byte[384 * 1024];
            for (int pos = 0; pos < chunk.length; pos += 4096) {
                chunk[pos] = (byte) (index + pos / 4096);
            }
            retained[index] = chunk;
            checksum += retained[(index + 1) % retained.length] == null ? 0
                : retained[(index + 1) % retained.length][4096];
            if (frame >= 0) {
                times[frame] = System.nanoTime() - tick;
            }
        }
        long wallMs = (System.nanoTime() - start) / 1_000_000;
        long cpuMs = (os.getProcessCpuTime() - cpuStart) / 1_000_000;
        Arrays.sort(times);
        System.out.printf(java.util.Locale.ROOT,
            "initialMiB=%d finalMiB=%d wallMs=%d cpuMs=%d p99Ms=%.3f maxMs=%.3f check=%d%n",
            initialMiB, runtime.totalMemory() / MIB, wallMs, cpuMs, times[(frames * 99 / 100) - 1] / 1e6,
            times[frames - 1] / 1e6, checksum);
    }
}
