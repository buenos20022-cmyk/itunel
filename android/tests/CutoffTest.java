import dev.simple.tunnel.DailyCutoff;
import java.time.Instant;import java.util.TimeZone;
public class CutoffTest {
static int checks;
static void check(String now,String expected){long n=Instant.parse(now).toEpochMilli();long t=DailyCutoff.next(n);if(t!=Instant.parse(expected).toEpochMilli()||t<=n)throw new AssertionError(now);checks++;}
public static void main(String[] args){for(String zone:new String[]{"UTC","America/Chicago","Asia/Tokyo"}){TimeZone.setDefault(TimeZone.getTimeZone(zone));check("2026-10-15T00:59:59Z","2026-10-15T01:00:00Z");check("2026-10-15T01:00:00Z","2026-10-16T01:00:00Z");check("2026-10-15T01:00:01Z","2026-10-16T01:00:00Z");check("2026-12-31T23:59:59Z","2027-01-01T01:00:00Z");check("2028-02-28T23:59:59Z","2028-02-29T01:00:00Z");check("2026-11-01T00:00:00Z","2026-11-01T01:00:00Z");}System.out.println("UTC schedule: "+checks+" checks passed");}}
