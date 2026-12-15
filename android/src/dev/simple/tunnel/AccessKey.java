package dev.simple.tunnel;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

public final class AccessKey {
    public final String host, method, password, prefix;
    public final int port;

    private AccessKey(String h, int p, String m, String s, String x) {
        host = h; port = p; method = m; password = s; prefix = x;
    }

    static String decode(String s) {
        try {
            return new String(Base64.getUrlDecoder().decode(s), StandardCharsets.UTF_8);
        } catch (Exception e) {
            return new String(Base64.getDecoder().decode(s), StandardCharsets.UTF_8);
        }
    }

    static String unquote(String s) throws Exception {
        return URLDecoder.decode(s.replace("+", "%2B"), "UTF-8");
    }

    /** Адрес сервера для показа на экране, без секретов. */
    public String address() {
        return (host.contains(":") ? "[" + host + "]" : host) + ":" + port;
    }

    /** Имя из части ссылки после #, либо пустая строка. */
    public static String label(String input) {
        int hash = input.indexOf('#');
        if (hash < 0) return "";
        String raw = input.substring(hash + 1);
        try {
            return unquote(raw).trim();
        } catch (Exception e) {
            return raw.trim();
        }
    }

    /** Ссылка без имени: по ней сравниваются дубликаты. */
    public static String withoutLabel(String input) {
        return input.trim().split("#", 2)[0];
    }

    public static AccessKey parse(String input) throws Exception {
        if (input != null && input.trim().startsWith("vless://"))
            throw new Exception("Ссылки vless:// это приложение не поддерживает. Нужен ключ ss://.");
        try {
            String s = input.trim();
            if (!s.startsWith("ss://")) throw new Exception();
            s = s.substring(5).split("#", 2)[0];
            String prefix = "";
            int q = s.indexOf('?');
            if (q >= 0) {
                String query = s.substring(q + 1);
                s = s.substring(0, q);
                for (String part : query.split("&")) {
                    String[] kv = part.split("=", 2);
                    if (kv[0].equals("prefix") && kv.length == 2) prefix = unquote(kv[1]);
                    else if (!kv[0].equals("outline") && !part.isEmpty()) throw new Exception();
                }
            }
            if (s.endsWith("/")) s = s.substring(0, s.length() - 1);
            if (!s.contains("@")) s = decode(s);
            int at = s.lastIndexOf('@');
            if (at < 1) throw new Exception();
            String auth = s.substring(0, at);
            auth = auth.contains(":") ? unquote(auth) : decode(auth);
            int colon = auth.indexOf(':');
            if (colon < 1 || colon == auth.length() - 1) throw new Exception();
            String method = auth.substring(0, colon);
            if (!method.equals("aes-256-gcm") && !method.equals("aes-192-gcm")
                    && !method.equals("aes-128-gcm") && !method.equals("chacha20-ietf-poly1305"))
                throw new Exception();
            URI uri = new URI("ss://" + s.substring(at + 1));
            String host = uri.getHost();
            int port = uri.getPort();
            if (host == null || host.isEmpty() || port < 1 || port > 65535 || uri.getRawUserInfo() != null
                    || !(uri.getPath().isEmpty() || uri.getPath().equals("/")))
                throw new Exception();
            if (host.startsWith("[")) host = host.substring(1, host.length() - 1);
            return new AccessKey(host, port, method, auth.substring(colon + 1), prefix);
        } catch (Exception e) {
            throw new Exception("Нужен обычный ключ ss:// с поддерживаемым шифром. Динамические ключи и плагины пока не поддерживаются.");
        }
    }
}
