"""Smoke test a signed-out AgentOnDemand debug install on a dedicated emulator."""
import argparse
import base64
import json
import re
import subprocess
import threading
import time
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--serial", required=True)
parser.add_argument("--gateway", action="store_true",
                    help="Pair a fresh install to a local fixture and test chat. Requires Python websockets >= 13.")
args = parser.parse_args()
serial = args.serial
if not re.fullmatch(r"emulator-\d+", serial):
    parser.error("Use a disposable Android emulator")
package = "com.doctordurant.agentondemand.android"


def shell(*args):
    return subprocess.check_output(["adb", "-s", serial, "shell", *map(str, args)], timeout=25)


def screen():
    for attempt in range(3):
        time.sleep(0.8)
        try:
            xml = shell("uiautomator dump /data/local/tmp/agent-nav.xml >/dev/null && cat /data/local/tmp/agent-nav.xml && rm /data/local/tmp/agent-nav.xml")
            return list(ET.fromstring(xml.split(b"</hierarchy>")[0] + b"</hierarchy>").iter("node"))
        except (subprocess.CalledProcessError, ET.ParseError):
            if attempt == 2:
                raise


def find(nodes, label):
    return next((n for n in reversed(nodes) if label.casefold() in
                 (n.get("text", "").casefold(), n.get("content-desc", "").casefold())), None)


def press(nodes, label):
    node = find(nodes, label)
    assert node is not None, f"Missing {label}"
    x, y, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
    shell("input", "tap", (x + right) // 2, (y + bottom) // 2)


def tap(nodes, label):
    press(nodes, label)
    return screen()


def launch():
    shell("am", "force-stop", package)
    shell("am", "start", "-W", "-n", package + "/agent.on.demand.android.MainActivity")
    for _ in range(4):
        nodes = screen()
        if find(nodes, "Node") is not None:
            return nodes
    raise AssertionError("App did not finish launching")


def enter(nodes, label, value):
    press(nodes, label)
    time.sleep(1)
    shell("input", "text", value)
    shell("input", "keyevent", "KEYCODE_BACK")
    return screen()


def gateway_test(nodes):
    from websockets.sync.server import serve
    from websockets.exceptions import ConnectionClosed

    history = [{"role": "assistant", "content": "Welcome to Studio"}]
    key = "agent:studio:agentondemand-chat"
    node_logins = []

    def gateway(ws):
        ws.send(json.dumps(dict(type="event", event="connect.challenge", payload=dict(nonce="fixture"))))
        try:
            for raw in ws:
                frame = json.loads(raw)
                method, params = frame["method"], frame["params"]
                if method == "connect":
                    role = params["role"]
                    auth = dict(role=role, deviceToken="fixture-" + role)
                    if role == "node":
                        node_logins.append(params["auth"])
                        if "bootstrapToken" in params["auth"]:
                            auth["deviceTokens"] = [dict(role="operator", deviceToken="fixture-operator",
                                                         scopes=["operator.read", "operator.write"])]
                    else:
                        assert params["auth"] == {"deviceToken": "fixture-operator"}
                    payload = dict(type="hello-ok", protocol=4, auth=auth)
                elif method == "agents.list":
                    payload = dict(defaultId="studio", agents=[dict(id="studio", name="Studio")])
                elif method == "chat.history":
                    assert params["sessionKey"] == key
                    payload = dict(sessionId="fixture", messages=history)
                elif method == "chat.send":
                    assert params["sessionKey"] == key and params["sessionId"] == "fixture"
                    assert params["message"] == "Hello" and len(history) == 1
                    history.append(dict(role="user", content=params["message"]))
                    payload = dict(runId=params["idempotencyKey"], status="started")
                else:
                    raise AssertionError(method)
                ws.send(json.dumps(dict(type="res", id=frame["id"], ok=True, payload=payload)))
                if method == "chat.send":
                    history.append(dict(role="assistant", content="Reply received"))
                    event = dict(state="final", runId=payload["runId"], sessionKey=key, message=history[-1])
                    ws.send(json.dumps(dict(type="event", event="chat", payload=event)))
        except ConnectionClosed:
            pass  # Force-stopping the app interrupts the gateway socket.

    def studio(nodes):
        for _ in range(3):
            if find(nodes, "Studio") is not None:
                break
            shell("input", "swipe", width // 2, height // 4, width // 2, height * 3 // 4, 380)
            nodes = screen()
        nodes = tap(nodes, "Studio")
        assert find(nodes, "Welcome to Studio") is not None
        return nodes

    assert find(nodes, "Connect as Node") is not None and find(nodes, "Idle") is not None, "Use a fresh install"
    reverse = ["adb", "-s", serial, "reverse"]
    with serve(gateway, "127.0.0.1", 0) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        port = server.socket.getsockname()[1]
        device_port = int(subprocess.check_output(reverse + ["tcp:0", f"tcp:{port}"]))
        try:
            setup = dict(url=f"ws://127.0.0.1:{device_port}", bootstrapToken="fixture")
            code = base64.urlsafe_b64encode(json.dumps(setup).encode()).decode().rstrip("=")
            nodes = enter(nodes, "Or paste setup code", code)
            nodes = studio(tap(nodes, "Apply Setup Code"))
            nodes = enter(nodes, "Message", "Hello")
            assert find(tap(nodes, "Send"), "Reply received") is not None
            assert find(studio(launch()), "Reply received") is not None
            assert node_logins == [{"bootstrapToken": "fixture"}, {"deviceToken": "fixture-node"}]
            assert len(history) == 3
            print("PASS gateway pairing, direct chat, saved grants and history after cold launch")
        finally:
            shell("am", "force-stop", package)
            subprocess.run(reverse + ["--remove", f"tcp:{device_port}"], check=True)
            server.shutdown()


nodes = launch()
assert find(nodes, "Scan Setup QR") is not None, "Gateway setup should open first"
assert find(nodes, "missing icon") is None, "Use icons supported by Skip on the gateway screen"
width, height = map(int, re.findall(rb"(\d+)x(\d+)", shell("wm", "size"))[-1])
if args.gateway:
    gateway_test(nodes)
    raise SystemExit(0)
for tab, title in [("Voice", "Live Voice"), ("Node", "OpenClaw Node"),
                   ("Telegram", "Sign in to Telegram"), ("Settings", "Agent May Access")]:
    nodes = tap(nodes, tab)
    assert find(nodes, title) is not None, f"{tab} did not show {title}"
    print("PASS", tab, flush=True)

for _ in range(6):
    if find(nodes, "Review health access") is not None:
        break
    shell("input", "swipe", width // 2, height * 3 // 4, width // 2, height // 4, 380)
    nodes = screen()
nodes = tap(nodes, "Review health access")
summary = "\n".join(n.get("text", "") for n in nodes)
for name in ["Heart rate", "Steps", "Sleep"]:
    assert name + " — Not allowed" in summary, "Use a Health Connect emulator with all access denied"
assert find(nodes, "Choose access") is not None
tap(nodes, "Close")
print("PASS Health Connect denied access summary")
