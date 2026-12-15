package dev.simple.tunnel;
import android.content.Context;
import java.util.UUID;
import org.json.JSONArray;
import org.json.JSONObject;

/** Список туннелей пользователя. Встроенных ключей нет: всё, что здесь лежит, можно удалить. */
final class TunnelStore {
    private static final String LIST = "tunnels", OLD_KEY = "key";
    private static final int MAX_NAME = 40;

    private static JSONObject read(Context c) throws Exception {
        String saved;
        try {
            saved = SecureStore.get(c, LIST);
        } catch (Exception e) {
            throw new Exception("Не удалось прочитать сохранённые туннели. Очистите данные приложения и добавьте их заново.");
        }
        if (!saved.isEmpty()) return new JSONObject(saved);
        JSONObject root = new JSONObject().put("items", new JSONArray()).put("selected", "").put("autoOff", false);
        // Версия 0.3 хранила один ключ. Переносим его как обычный туннель.
        String old = "";
        try {
            old = SecureStore.get(c, OLD_KEY);
            if (!old.isEmpty()) AccessKey.parse(old);
        } catch (Exception e) {
            old = "";
        }
        if (!old.isEmpty()) append(root, "", old);
        SecureStore.put(c, LIST, root.toString());
        SecureStore.remove(c, OLD_KEY);
        return root;
    }

    private static void write(Context c, JSONObject root) throws Exception {
        SecureStore.put(c, LIST, root.toString());
    }

    private static int indexOf(JSONArray items, String id) throws Exception {
        for (int i = 0; i < items.length(); i++) if (items.getJSONObject(i).getString("id").equals(id)) return i;
        return -1;
    }

    private static String cleanName(String name) {
        String s = name == null ? "" : name.trim().replaceAll("\\s+", " ");
        return s.length() > MAX_NAME ? s.substring(0, MAX_NAME) : s;
    }

    private static void append(JSONObject root, String name, String key) throws Exception {
        String k = key == null ? "" : key.trim();
        AccessKey parsed = AccessKey.parse(k);
        JSONArray items = root.getJSONArray("items");
        for (int i = 0; i < items.length(); i++) {
            JSONObject t = items.getJSONObject(i);
            if (AccessKey.withoutLabel(t.getString("key")).equals(AccessKey.withoutLabel(k)))
                throw new Exception("Этот ключ уже добавлен: " + t.getString("name"));
        }
        String n = cleanName(name);
        if (n.isEmpty()) n = cleanName(AccessKey.label(k));
        if (n.isEmpty()) n = parsed.host;
        String id = UUID.randomUUID().toString();
        items.put(new JSONObject().put("id", id).put("name", n).put("key", k));
        if (root.getString("selected").isEmpty()) root.put("selected", id);
    }

    static synchronized void add(Context c, String name, String key) throws Exception {
        JSONObject root = read(c);
        append(root, name, key);
        write(c, root);
    }

    static synchronized void rename(Context c, String id, String name) throws Exception {
        String n = cleanName(name);
        if (n.isEmpty()) throw new Exception("Введите название.");
        JSONObject root = read(c);
        JSONArray items = root.getJSONArray("items");
        int i = indexOf(items, id);
        if (i < 0) throw new Exception("Туннель не найден.");
        items.getJSONObject(i).put("name", n);
        write(c, root);
    }

    static synchronized void remove(Context c, String id) throws Exception {
        JSONObject root = read(c);
        JSONArray items = root.getJSONArray("items");
        int i = indexOf(items, id);
        if (i < 0) return;
        items.remove(i);
        if (root.getString("selected").equals(id))
            root.put("selected", items.length() > 0 ? items.getJSONObject(0).getString("id") : "");
        write(c, root);
    }

    static synchronized void select(Context c, String id) throws Exception {
        JSONObject root = read(c);
        if (indexOf(root.getJSONArray("items"), id) < 0) throw new Exception("Туннель не найден.");
        root.put("selected", id);
        write(c, root);
    }

    static synchronized void setAutoOff(Context c, boolean on) throws Exception {
        JSONObject root = read(c);
        root.put("autoOff", on);
        write(c, root);
    }

    static synchronized boolean autoOff(Context c) throws Exception {
        return read(c).getBoolean("autoOff");
    }

    /** Выбранный туннель с полями id, name, key или null, если список пуст. */
    static synchronized JSONObject selected(Context c) throws Exception {
        JSONObject root = read(c);
        JSONArray items = root.getJSONArray("items");
        int i = indexOf(items, root.getString("selected"));
        return i < 0 ? null : items.getJSONObject(i);
    }

    /** Данные для экрана. Сами ключи в WebView не передаются. */
    static synchronized JSONObject view(Context c) throws Exception {
        JSONObject root = read(c);
        JSONArray items = root.getJSONArray("items"), out = new JSONArray();
        for (int i = 0; i < items.length(); i++) {
            JSONObject t = items.getJSONObject(i);
            out.put(new JSONObject().put("id", t.getString("id")).put("name", t.getString("name"))
                    .put("address", AccessKey.parse(t.getString("key")).address()));
        }
        return new JSONObject().put("items", out).put("selected", root.getString("selected"))
                .put("autoOff", root.getBoolean("autoOff"));
    }
}
