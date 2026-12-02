package com.telecom.monitor;

import com.telecom.config.BenchmarkConfig;
import java.io.*;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.TimeUnit;

/** Windows host process CPU/RSS and MySQL container CPU/memory. Missing values stay blank. */
public class ResourceMonitor implements AutoCloseable {
    private final BenchmarkConfig config;
    private final Path directory;
    private final long toolPid = ProcessHandle.current().pid();
    private final long serverPid;
    private final String container;
    private final int cpus = Runtime.getRuntime().availableProcessors();
    private volatile boolean running;
    private Thread thread;
    private final List<Sample> samples = Collections.synchronizedList(new ArrayList<>());
    private record Sample(double elapsed, Double serverCpu, Double serverRam, Double toolCpu, Double toolRam, Double mysqlCpu, Double mysqlRam) {}
    private record ProcessStats(double cpuSeconds, Double ramMib) {}

    public ResourceMonitor(BenchmarkConfig config, Path directory, Path projectRoot) {
        this.config = config; this.directory = directory;
        long pid = config.serverPid();
        if (pid == 0) {
            int port = URI.create(config.baseUrl()).getPort();
            if (port > 0 && windows()) {
                try {
                    String value = command(projectRoot, "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                            "Get-NetTCPConnection -State Listen -LocalPort " + port + " | Select-Object -First 1 -ExpandProperty OwningProcess");
                    pid = Long.parseLong(value.trim());
                } catch (Exception ignored) { pid = 0; }
            }
        }
        serverPid = pid;
        String id = config.mysqlContainer();
        if (id.isBlank()) {
            try { id = command(projectRoot, "docker", "compose", "ps", "-q", "mysql").strip(); }
            catch (Exception ignored) { id = ""; }
        }
        container = id.matches("[a-zA-Z0-9_.-]+") ? id : "";
    }

    public void start() {
        running = true;
        thread = new Thread(this::sampleLoop, "performance-resource-monitor");
        thread.setDaemon(true); thread.start();
    }

    private void sampleLoop() {
        long start = System.nanoTime();
        Map<Long, ProcessStats> initial = processStats();
        long prevTime = System.nanoTime();
        double prevServer = cpu(initial, serverPid), prevTool = cpu(initial, toolPid);
        try (PrintWriter out = new PrintWriter(Files.newBufferedWriter(directory.resolve("resources.csv")))) {
            out.println("elapsed_s,server_cpu_pct_host,server_working_set_mib,tool_cpu_pct_host,tool_working_set_mib,mysql_cpu_pct_docker,mysql_memory_mib");
            while (running) {
                Thread.sleep(config.resourceSampleSeconds() * 1000L);
                if (!running) break;
                Map<Long, ProcessStats> process = processStats();
                long now = System.nanoTime();
                double s = cpu(process, serverPid), t = cpu(process, toolPid), dt = (now-prevTime)/1e9;
                Double sc = cpuPercent(prevServer, s, dt), tc = cpuPercent(prevTool, t, dt);
                prevServer = s; prevTool = t; prevTime = now;
                Double mc = null, mr = null;
                if (!container.isBlank()) {
                    try {
                        String line = command(null, "docker", "stats", "--no-stream", "--format", "{{.CPUPerc}}|{{.MemUsage}}", container);
                        String[] parts = line.strip().split("\\|");
                        mc = Double.parseDouble(parts[0].replace("%", "").trim());
                        mr = mib(parts[1].split("/")[0].trim());
                    } catch (Exception ignored) { }
                }
                Sample sample = new Sample((now-start)/1e9, sc, ram(process, serverPid), tc, ram(process, toolPid), mc, mr);
                samples.add(sample);
                out.printf(Locale.ROOT, "%.3f,%s,%s,%s,%s,%s,%s%n", sample.elapsed(), value(sc), value(sample.serverRam()),
                        value(tc), value(sample.toolRam()), value(mc), value(mr));
                out.flush();
            }
        } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        catch (IOException e) { System.err.println("Resource logging failed: " + e.getMessage()); }
    }

    private Double cpuPercent(double prev, double next, double seconds) {
        return prev < 0 || next < prev || seconds <= 0 ? null : (next-prev)/seconds*100/cpus;
    }
    private double cpuSeconds(long pid) {
        if (pid <= 0) return -1;
        return ProcessHandle.of(pid).flatMap(p -> p.info().totalCpuDuration()).map(Duration::toNanos).map(n -> n/1e9).orElse(-1.0);
    }
    private Map<Long, ProcessStats> processStats() {
        Map<Long, ProcessStats> result = new HashMap<>();
        if (windows()) {
            try {
                String ids = serverPid > 0 ? serverPid + "," + toolPid : Long.toString(toolPid);
                String output = command(null, "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                        "Get-Process -Id " + ids + " -ErrorAction SilentlyContinue | ForEach-Object { '{0}|{1}|{2}' -f $_.Id,$_.TotalProcessorTime.TotalMilliseconds,$_.WorkingSet64 }");
                for (String line : output.lines().toList()) {
                    String[] p = line.trim().split("\\|");
                    if (p.length == 3) result.put(Long.parseLong(p[0]), new ProcessStats(Double.parseDouble(p[1].replace(',', '.'))/1000.0, Long.parseLong(p[2])/1048576.0));
                }
            } catch (Exception ignored) { }
        }
        if (serverPid > 0) result.putIfAbsent(serverPid, new ProcessStats(cpuSeconds(serverPid), null));
        result.putIfAbsent(toolPid, new ProcessStats(cpuSeconds(toolPid), null));
        return result;
    }
    private static double cpu(Map<Long, ProcessStats> map, long pid) {
        return map.containsKey(pid) ? map.get(pid).cpuSeconds() : -1;
    }
    private static Double ram(Map<Long, ProcessStats> map, long pid) {
        return map.containsKey(pid) ? map.get(pid).ramMib() : null;
    }
    private static boolean windows() { return System.getProperty("os.name").toLowerCase(Locale.ROOT).contains("win"); }
    private static Double mib(String text) {
        var m = java.util.regex.Pattern.compile("([0-9.]+)\\s*(B|kB|KB|KiB|MB|MiB|GB|GiB|TB|TiB)").matcher(text);
        if (!m.matches()) return null;
        double n = Double.parseDouble(m.group(1));
        return switch (m.group(2)) {
            case "B" -> n/1048576; case "kB", "KB" -> n*1000/1048576; case "KiB" -> n/1024;
            case "MB" -> n*1_000_000/1048576; case "MiB" -> n; case "GB" -> n*1_000_000_000/1048576;
            case "GiB" -> n*1024; case "TB" -> n*1_000_000_000_000L/1048576; case "TiB" -> n*1048576; default -> null;
        };
    }
    private static String command(Path dir, String... args) throws IOException, InterruptedException {
        ProcessBuilder pb = new ProcessBuilder(args).redirectErrorStream(true);
        if (dir != null) pb.directory(dir.toFile());
        Process p = pb.start();
        try {
            if (!p.waitFor(8, TimeUnit.SECONDS)) throw new IOException("Monitor command timeout");
            String text = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            if (p.exitValue() != 0) throw new IOException("Monitor command failed");
            return text;
        } finally { if (p.isAlive()) p.destroyForcibly(); }
    }
    private static String value(Double d) { return d == null ? "" : String.format(Locale.ROOT, "%.3f", d); }
    public String summary() {
        List<Sample> copy;
        synchronized (samples) { copy = List.copyOf(samples); }
        StringBuilder b = new StringBuilder("\nRESOURCE SAMPLES (approximate; during load + drain)\n");
        b.append("Server PID: ").append(serverPid).append(" | Tool PID: ").append(toolPid).append(" | MySQL: ").append(container.isBlank()?"not detected":container).append("\n");
        b.append("Host CPU normalized by ").append(cpus).append(" logical CPUs; Docker CPU uses Docker's scale. RAM is MiB.\n");
        String[] names = {"Server CPU %", "Server RAM MiB", "Tool CPU %", "Tool RAM MiB", "MySQL CPU %", "MySQL RAM MiB"};
        for (int i = 0; i < names.length; i++) {
            final int k = i;
            var stats = copy.stream().map(x -> switch(k) {case 0 -> x.serverCpu(); case 1 -> x.serverRam(); case 2 -> x.toolCpu(); case 3 -> x.toolRam(); case 4 -> x.mysqlCpu(); default -> x.mysqlRam();})
                    .filter(Objects::nonNull).mapToDouble(Double::doubleValue).summaryStatistics();
            b.append(names[i]).append(": ").append(stats.getCount()==0?"N/A":String.format(Locale.ROOT,"avg %.2f, observed peak %.2f (%d samples)",stats.getAverage(),stats.getMax(),stats.getCount())).append('\n');
        }
        return b.toString();
    }
    @Override public void close() {
        running = false;
        if (thread != null) { thread.interrupt(); try { thread.join(10_000); } catch (InterruptedException e) { Thread.currentThread().interrupt(); } }
    }
}
