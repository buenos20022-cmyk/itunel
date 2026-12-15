import Foundation

// Проверка разбора ключей. Все ключи здесь выдуманные.

var checks = 0
func ok(_ condition: Bool, _ name: String) {
    guard condition else { print("FAIL: \(name)"); exit(1) }
    checks += 1
}
func bad(_ link: String, _ name: String) {
    if (try? AccessKey(link)) != nil { print("FAIL, accepted: \(name)"); exit(1) }
    checks += 1
}
func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") }

let auth = b64("chacha20-ietf-poly1305:test:password")
var key = try AccessKey("ss://\(auth)@192.0.2.1:443/?outline=1#VDSina%20%D0%AE%D0%BB%D1%8F")
var out = key.outbound(serverIP: "192.0.2.1")
ok(key.host == "192.0.2.1" && key.port == 443, "ss endpoint")
ok(key.label == "VDSina Юля", "label")
ok(out["method"] as? String == "chacha20-ietf-poly1305" && out["password"] as? String == "test:password", "ss auth")
key = try AccessKey(" ss://\(auth)@[2001:db8::1]:80 \n")
ok(key.host == "2001:db8::1" && key.address == "[2001:db8::1]:80", "ipv6")
key = try AccessKey("ss://" + b64("aes-256-gcm:se@c/ret@example.com:1234"))
ok(key.port == 1234 && key.outbound(serverIP: "x")["password"] as? String == "se@c/ret", "legacy")
key = try AccessKey("ss://\(auth)@example.com:1#Юля")
ok(key.label == "Юля", "raw cyrillic label")

let uuid = "11111111-2222-3333-4444-555555555555"
let reality = "vless://\(uuid)@192.0.2.2:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.example.com&fp=chrome&pbk=KEY_-1&sid=ab12&type=tcp#PC"
key = try AccessKey(reality)
out = key.outbound(serverIP: "192.0.2.2")
let tls = out["tls"] as! [String: Any], r = tls["reality"] as! [String: Any]
ok(out["uuid"] as? String == uuid && out["flow"] as? String == "xtls-rprx-vision", "vless user")
ok(tls["server_name"] as? String == "www.example.com" && r["public_key"] as? String == "KEY_-1" && r["short_id"] as? String == "ab12", "reality")

bad("", "empty")
bad("https://example.com", "https")
bad("ss://broken", "broken")
bad("ss://\(auth)@example.com:99999", "port")
bad("ss://\(auth)@example.com:443?plugin=x", "plugin")
bad("ss://" + b64("rc4:x") + "@example.com:443", "cipher")
bad("vless://not-a-uuid@example.com:443?security=tls", "uuid")
bad("vless://\(uuid)@example.com:443?security=none", "no tls")
bad("vless://\(uuid)@example.com:443?security=reality", "no pbk")
bad("vless://\(uuid)@example.com:443?security=tls&type=ws", "ws")
print("Core: \(checks) checks passed")
