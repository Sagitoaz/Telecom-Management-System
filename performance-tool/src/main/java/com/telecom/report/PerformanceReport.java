package com.telecom.report;

import com.telecom.config.BenchmarkConfig;
import com.telecom.model.*;
import com.telecom.verification.DatabaseVerifier.VerificationResult;
import java.io.IOException;
import java.io.PrintWriter;
import java.nio.file.*;
import java.util.*;
import java.util.function.ToLongFunction;

public class PerformanceReport {
    private final Path directory;
    public PerformanceReport(Path directory) { this.directory = directory; }

    public void writeRequests(LoadResult load) throws IOException {
        try (PrintWriter out = new PrintWriter(Files.newBufferedWriter(directory.resolve("requests.csv")))) {
            out.println("sequence,request_id,account_id,subscriber_id,subscription_id,amount_vnd,hot,expected_failure,http_status,business_status,result_code,correlation_id,transaction_id,response_ms,transaction_total_ms,transaction_attempts,error");
            for (RequestResult r : load.results()) {
                MoneyTestRequest q = r.request();
                out.println(prefix(q) + "," + r.statusCode() + "," + csv(r.businessStatus()) + "," + csv(r.resultCode()) + ","
                        + csv(r.correlationId()) + "," + csv(r.transactionId()) + "," + millis(r.latencyNanos()) + ","
                        + millis(r.transactionNanos()) + "," + (r.attempts() < 0 ? "" : r.attempts()) + "," + csv(r.errorMessage()));
            }
            for (MoneyTestRequest q : load.dropped()) out.println(prefix(q) + ",,DROPPED,,,,,,," + csv("Not sent"));
        }
    }
    private String prefix(MoneyTestRequest q) {
        return q.sequence() + "," + q.requestId() + "," + q.target().accountId() + "," + q.target().subscriberId() + ","
                + q.target().subscriptionId() + "," + q.amountVnd() + "," + q.hot() + "," + q.expectedFailure();
    }
    private static String csv(String s) { return "\"" + (s == null ? "" : s.replace("\"", "\"\"").replace('\r',' ').replace('\n',' ')) + "\""; }
    private static String millis(long nanos) { return nanos < 0 ? "" : String.format(Locale.ROOT, "%.3f", nanos / 1e6); }
    private static double percent(long part, long total) { return total == 0 ? 0 : 100.0 * part / total; }
    private static String timing(List<RequestResult> data, ToLongFunction<RequestResult> getter) {
        var s = data.stream().mapToLong(getter).filter(v -> v >= 0).summaryStatistics();
        return s.getCount() == 0 ? "N/A" : String.format(Locale.ROOT, "avg %.3f ms | min %.3f ms | max %.3f ms | samples %d",
                s.getAverage()/1e6, s.getMin()/1e6, s.getMax()/1e6, s.getCount());
    }
    public boolean writeSummary(BenchmarkConfig c, LoadResult load, long databaseRows,
                                VerificationResult verification, String resourceSummary) throws IOException {
        List<RequestResult> results = load.results();
        long sent = results.size(), dropped = load.dropped().size();
        long hot = results.stream().filter(r -> r.request().hot()).count();
        long intentional = results.stream().filter(r -> r.request().expectedFailure()).count();
        long success = results.stream().filter(RequestResult::isSuccess).count();
        long correctSuccess = results.stream().filter(r -> r.isCorrectSuccess(c.operation())).count();
        long expectedFailed = results.stream().filter(r -> r.isExpectedFailure(c.operation())).count();
        long technical = results.stream().filter(RequestResult::isTechnicalError).count();
        long unexpected = sent - correctSuccess - expectedFailed - technical;
        long timingCount = results.stream().filter(r -> !r.isTechnicalError() && r.transactionNanos() >= 0 && r.attempts() > 0).count();
        double seconds = load.elapsedNanos()/1e9;
        double rps = sent / seconds, tps = correctSuccess / seconds;
        boolean workload = dropped == 0 && sent == c.totalRequests() && hot*100 == sent*c.hotPercent() && intentional*100 == sent*c.errorPercent();
        boolean correct = unexpected == 0 && technical == 0 && verification.passed() && verification.databaseSuccess() == correctSuccess && verification.databaseFailed() == expectedFailed;
        boolean timingOk = !c.requireTransactionTiming() || timingCount == sent;
        boolean pass = workload && correct && tps >= 30 && timingOk;
        String summary = String.format(Locale.ROOT, """
                ========== TELECOM PERFORMANCE TEST ==========
                Caller / Run ID         : %s
                Operation               : %s
                Base URL                : %s
                Java                    : %s
                OS                      : %s
                DB business rows before : %d
                Target RPS              : %d
                Target successful TPS   : 30
                Planned duration (s)    : %d
                Max in-flight           : %d
                Amount (valid) VND      : %d
                Random seed             : %d
                Planned hot / error %%   : %d / %d
                
                ---------------- REQUESTS ----------------
                Scheduled               : %d
                Sent (HTTP attempts)    : %d
                Completed client tasks  : %d
                Dropped (not sent)      : %d
                Hot requests            : %d (%.2f%% of sent)
                Intentional bad requests: %d (%.2f%% of sent)
                
                ---------------- RESULTS -----------------
                HTTP business success   : %d (%.2f%% of sent)
                Correct valid success   : %d
                Expected business reject: %d (%.2f%% of sent)
                Unexpected result       : %d
                Technical errors        : %d
                
                ---------------- PERFORMANCE -------------
                Total elapsed incl drain: %.3f s
                Drain / scheduling tail : %.3f s
                Actual RPS (full run)   : %.3f
                Successful TPS (full)   : %.3f
                Response time (all)     : %s
                Response time (success) : %s
                Response time (reject)  : %s
                Transaction total time  : %s
                Valid timing coverage   : %d/%d
                Transaction timing includes all attempts, excludes acquisition, close and retry sleep.
                
                ---------------- VERIFICATION ------------
                DB committed successes  : %d
                DB committed failures   : %d
                Verification issues     : %d
                Workload exact ratios   : %s
                Financial/API integrity : %s
                Transaction timing      : %s
                30 TPS target           : %s
                OVERALL                 : %s
                """, c.callerId(), c.operation(), c.baseUrl(), System.getProperty("java.version"), System.getProperty("os.name"),
                databaseRows, c.targetRps(), c.durationSeconds(), c.maxInFlight(), c.amountVnd(), c.randomSeed(), c.hotPercent(), c.errorPercent(),
                c.totalRequests(), sent, sent, dropped, hot, percent(hot,sent), intentional, percent(intentional,sent),
                success, percent(success,sent), correctSuccess, expectedFailed, percent(expectedFailed,sent), unexpected, technical,
                seconds, Math.max(0, seconds-c.durationSeconds()), rps, tps,
                timing(results, RequestResult::latencyNanos), timing(results.stream().filter(r->r.isCorrectSuccess(c.operation())).toList(), RequestResult::latencyNanos),
                timing(results.stream().filter(r->r.isExpectedFailure(c.operation())).toList(), RequestResult::latencyNanos),
                timing(results.stream().filter(r->!r.isTechnicalError() && r.attempts()>0).toList(), RequestResult::transactionNanos), timingCount, sent,
                verification.databaseSuccess(), verification.databaseFailed(), verification.issues(), yes(workload), yes(correct),
                c.requireTransactionTiming() ? yes(timingOk) : "OPTIONAL (see coverage)", yes(tps>=30), yes(pass));
        summary += resourceSummary;
        Files.writeString(directory.resolve("summary.log"), summary);
        Files.writeString(directory.resolve("summary.csv"), "operation,target_rps,seconds,sent,dropped,hot,expected_bad,correct_success,expected_failed,unexpected,technical,rps,tps,db_rows,verification_issues,timing_samples,pass\n"
                + String.format(Locale.ROOT,"%s,%d,%.3f,%d,%d,%d,%d,%d,%d,%d,%d,%.3f,%.3f,%d,%d,%d,%s%n", c.operation(),c.targetRps(),seconds,sent,dropped,hot,intentional,correctSuccess,expectedFailed,unexpected,technical,rps,tps,databaseRows,verification.issues(),timingCount,pass));
        System.out.println(summary);
        return pass;
    }
    private static String yes(boolean pass) { return pass ? "PASS" : "FAIL"; }
}
