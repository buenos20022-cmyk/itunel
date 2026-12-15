package dev.simple.tunnel;
import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Строки в настройках приложения, зашифрованные ключом из Android Keystore. Формат тот же, что в 0.3. */
final class SecureStore {
    private static final String ALIAS = "access-key";

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("local", Context.MODE_PRIVATE);
    }

    private static SecretKey secret() throws Exception {
        KeyStore k = KeyStore.getInstance("AndroidKeyStore");
        k.load(null);
        if (!k.containsAlias(ALIAS)) {
            KeyGenerator g = KeyGenerator.getInstance("AES", "AndroidKeyStore");
            g.init(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes("GCM").setEncryptionPaddings("NoPadding").build());
            g.generateKey();
        }
        return (SecretKey) k.getKey(ALIAS, null);
    }

    static void put(Context c, String name, String value) throws Exception {
        Cipher x = Cipher.getInstance("AES/GCM/NoPadding");
        x.init(Cipher.ENCRYPT_MODE, secret());
        String v = Base64.encodeToString(x.getIV(), Base64.NO_WRAP) + ":"
                + Base64.encodeToString(x.doFinal(value.getBytes(StandardCharsets.UTF_8)), Base64.NO_WRAP);
        if (!prefs(c).edit().putString(name, v).commit()) throw new Exception("Не удалось сохранить данные.");
    }

    /** Пустая строка, если записи нет. Ошибка расшифровки не скрывается, чтобы не затереть данные. */
    static String get(Context c, String name) throws Exception {
        String s = prefs(c).getString(name, "");
        if (s.isEmpty()) return "";
        String[] p = s.split(":");
        Cipher x = Cipher.getInstance("AES/GCM/NoPadding");
        x.init(Cipher.DECRYPT_MODE, secret(), new GCMParameterSpec(128, Base64.decode(p[0], Base64.NO_WRAP)));
        return new String(x.doFinal(Base64.decode(p[1], Base64.NO_WRAP)), StandardCharsets.UTF_8);
    }

    static void remove(Context c, String name) {
        prefs(c).edit().remove(name).commit();
    }
}
