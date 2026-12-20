"""Движок присылает серверу Reality ключ X25519MLKEM768: без него Xray 26 не пускает клиента.
Запуск: python3 Tests/reality.py путь/к/sing-box config.json (config.json: вывод itunel-helper --config для vless://)."""
import json, os, socket, subprocess, sys, tempfile, time

out = json.load(open(sys.argv[2]))["outbounds"][0]
assert out["tls"]["reality"]["enabled"]
server = socket.create_server(("127.0.0.1", 0))
server.settimeout(20)
probe = socket.create_server(("127.0.0.1", 0)); port = probe.getsockname()[1]; probe.close()
out.update(server="127.0.0.1", server_port=server.getsockname()[1])
config = os.path.join(tempfile.mkdtemp(), "client.json")
json.dump({"inbounds": [{"type": "socks", "listen": "127.0.0.1", "listen_port": port}], "outbounds": [out]}, open(config, "w"))
engine = subprocess.Popen([sys.argv[1], "run", "-c", config])
try:
    for _ in range(50):
        try: client = socket.create_connection(("127.0.0.1", port), 1); break
        except OSError: time.sleep(0.2)
    client.sendall(b"\x05\x01\x00"); client.recv(2)
    client.sendall(b"\x05\x01\x00\x01" + bytes([192, 0, 2, 9]) + b"\x01\xbb")
    time.sleep(0.5); client.sendall(b"hello")
    peer, _ = server.accept(); peer.settimeout(10)
    data = b""
    while len(data) < 5 or len(data) < 5 + int.from_bytes(data[3:5], "big"):
        part = peer.recv(8192)
        if not part: break
        data += part
finally:
    engine.terminate()
assert data[:1] == b"\x16" and data[5:6] == b"\x01", "это не приветствие TLS"
# Группа 0x11ec и длина её ключа 1216 байт.
assert b"\x11\xec\x04\xc0" in data, "в приветствии нет ключа X25519MLKEM768"
print("Reality: X25519MLKEM768 key share is present")
