package dev.simple.tunnel;
import java.time.*;
public final class DailyCutoff {
 public static long next(long now){ZonedDateTime utc=Instant.ofEpochMilli(now).atZone(ZoneOffset.UTC);ZonedDateTime next=utc.toLocalDate().atTime(1,0).atZone(ZoneOffset.UTC);if(!next.toInstant().isAfter(utc.toInstant()))next=next.plusDays(1);return next.toInstant().toEpochMilli();}
}
