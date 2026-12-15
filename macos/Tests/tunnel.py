"""Сквозная проверка на Mac для сборки: временный сервер Shadowsocks, служба, трафик, DNS.
Запуск: python3 Tests/tunnel.py путь/к/sing-box (служба уже установлена)."""
import base64, json, os, secrets, socket, subprocess, sys, tempfile, time

def sh(*a): return subprocess.run(a, capture_output=True, text=True).stdout.strip()

def ask(message):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(60)
    s.connect(f"/var/run/itunel3-{os.getuid()}.sock")
    s.sendall(json.dumps(message).encode() + b"\n")
    return json.loads(s.makefile().readline())

def dns():
    names = [n for n in sh("networksetup", "-listallnetworkservices").splitlines()[1:] if not n.startswith("*")]
    return {n: sh("networksetup", "-getdnsservers", n) for n in names}

interface = next(l.split()[1] for l in sh("route", "-n", "get", "default").splitlines() if "interface:" in l)
address = sh("ipconfig", "getifaddr", interface)
password = secrets.token_hex(16)
folder = tempfile.mkdtemp()
config, log = folder + "/server.json", folder + "/server.log"
json.dump({
    "log": {"level": "info"},
    "inbounds": [{"type": "shadowsocks", "listen": "0.0.0.0", "listen_port": 18388,
                  "method": "chacha20-ietf-poly1305", "password": password}],
    "outbounds": [{"type": "direct"}],
    "route": {"auto_detect_interface": True},
}, open(config, "w"))
server = subprocess.Popen([sys.argv[1], "run", "-c", config], stdout=open(log, "w"), stderr=subprocess.STDOUT)
before = dns()
ok = False
try:
    time.sleep(2)
    link = "ss://" + base64.b64encode(f"chacha20-ietf-poly1305:{password}".encode()).decode() + f"@{address}:18388"
    print("connect:", ask({"command": "connect", "id": "test", "key": link}))
    for _ in range(50):
        reply = ask({"command": "status"})
        if reply["state"] != "connecting": break
        time.sleep(1)
    print("status:", reply)
    assert reply["state"] == "on" and reply["status"] == "Подключён"
    assert set(dns().values()) == {"172.29.0.2"}, dns()
    print("HTTPS through tunnel:", sh("curl", "-s", "-o", "/dev/null", "-m", "15", "-w", "%{http_code}", "https://example.com/"))
    time.sleep(4)
    subprocess.run(["screencapture", "-x", "build/indicator-on.png"])  # вид приложения, если оно запущено
    text = open(log).read()
    print("connections seen by server:", text.count("inbound connection to"))
    assert "inbound connection to 1.1.1.1:53" in text and text.count("inbound connection to") >= 3
    ok = True
finally:
    print("disconnect:", ask({"command": "disconnect"}))
    server.terminate()
    if not ok:
        print("--- server\n" + open(log).read()[-3000:])
        print("--- engine\n" + sh("sudo", "cat", "/Library/Logs/iTUNEL-engine.log")[-3000:])
        print("--- service\n" + sh("sudo", "cat", "/Library/Logs/iTUNEL-service.log")[-2000:])
assert dns() == before, (before, dns())
assert sh("pgrep", "-f", "iTUNEL/sing-box run") == ""
print("Tunnel: traffic, DNS and restore checks passed")
