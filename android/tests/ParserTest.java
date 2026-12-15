import dev.simple.tunnel.AccessKey;

public class ParserTest {
    static int n = 0;
    static void ok(boolean x) { if (!x) throw new AssertionError("check " + (n + 1)); n++; }
    static void bad(String x) {
        try { AccessKey.parse(x); } catch (Exception e) { n++; return; }
        throw new AssertionError("Accepted invalid key");
    }
    public static void main(String[] args) throws Exception {
        String auth = java.util.Base64.getUrlEncoder().withoutPadding().encodeToString("chacha20-ietf-poly1305:test:password".getBytes("UTF-8"));
        AccessKey k = AccessKey.parse("ss://" + auth + "@example.com:443/?outline=1#name");
        ok(k.host.equals("example.com") && k.port == 443 && k.password.equals("test:password"));
        ok(k.address().equals("example.com:443"));
        k = AccessKey.parse("ss://" + auth + "@[2001:db8::1]:80?prefix=abc%20def");
        ok(k.host.equals("2001:db8::1") && k.prefix.equals("abc def"));
        ok(k.address().equals("[2001:db8::1]:80"));
        String legacy = java.util.Base64.getEncoder().encodeToString("aes-256-gcm:secret@example.com:1234".getBytes("UTF-8"));
        ok(AccessKey.parse("ss://" + legacy).port == 1234);
        bad("https://example.com");
        bad("ss://" + auth + "@example.com:99999");
        bad("ss://" + auth + "@example.com:443?plugin=x");
        bad("ss://broken");
        bad("vless://id@example.com:443");
        bad("");
        bad(null);
        ok(AccessKey.label("ss://x@h:1#VDSina%20%D0%AE%D0%BB%D1%8F").equals("VDSina Юля"));
        ok(AccessKey.label("ss://x@h:1#100%").equals("100%"));
        ok(AccessKey.label("ss://x@h:1").isEmpty());
        ok(AccessKey.withoutLabel(" ss://x@h:1#a ").equals("ss://x@h:1"));
        System.out.println("Parser: " + n + " checks passed");
    }
}
