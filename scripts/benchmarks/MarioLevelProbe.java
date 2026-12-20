import agents.sergeyKarakovskiy.Agent;
import engine.core.MarioGame;
import engine.core.MarioResult;
import java.lang.management.ManagementFactory;
import java.nio.file.Files;
import java.nio.file.Path;

public final class MarioLevelProbe {
    public static void main(String[] args) throws Exception {
        String level = Files.readString(Path.of(args[0]));
        boolean rendered = args.length > 1 && args[1].equals("--rendered");
        var os = ManagementFactory.getPlatformMXBean(com.sun.management.OperatingSystemMXBean.class);
        long start = System.nanoTime();
        long cpu = os.getProcessCpuTime();
        int ticks = 0;
        int wins = 0;
        for (int i = 0; i < (rendered ? 1 : 40); i++) {
            MarioGame game = new MarioGame();
            MarioResult result = rendered
                ? game.runGame(new Agent(), level, 60, 0, true, 60)
                : game.runGame(new Agent(), level, 60);
            ticks += result.getAgentEvents().size();
            if (result.getGameStatus() == engine.helper.GameStatus.WIN) wins++;
        }
        System.out.printf("ticks=%d wins=%d cpuMs=%d wallMs=%d%n", ticks, wins,
            (os.getProcessCpuTime() - cpu) / 1_000_000, (System.nanoTime() - start) / 1_000_000);
        if (rendered) System.exit(0);
    }
}
