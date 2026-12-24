"""Smoke test a signed-out AgentOnDemand install on a dedicated emulator."""
import argparse
import base64
import json
import queue
import re
import subprocess
import threading
import time
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--serial", required=True)
parser.add_argument("--gateway", action="store_true",
                    help="Pair a fresh install to a local fixture and test chat. Requires Python websockets >= 13.")
parser.add_argument("--voice", action="store_true",
                    help="Exercise full-screen voice with --gateway and a mic-enabled, silent test emulator.")
parser.add_argument("--actions", action="store_true",
                    help="Test action defaults, permission modes, validation and approval prompts with --gateway.")
parser.add_argument("--wear", action="store_true", help="Check a standalone round Wear OS emulator with --gateway.")
args = parser.parse_args()
if args.wear and (not args.gateway or args.actions):
    parser.error("--wear uses --gateway without --actions")
if args.actions and not args.gateway:
    parser.error("--actions requires --gateway")
if args.voice and not args.gateway:
    parser.error("--voice requires --gateway")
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
        if find(nodes, "Chats") is not None:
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
    sessions = []
    frames = []
    allow_ready = threading.Event()
    played = threading.Event()
    closed = threading.Event()
    received_info = threading.Event()
    node_sockets = []
    history_sockets = []
    sent_texts = []
    streaming = []
    reject_once = threading.Event()
    rejected = threading.Event()
    results = queue.Queue()

    def request_action(identifier, command, timeout_ms=25000, **params):
        request = dict(id=identifier, nodeId="test-node", command=command,
                       timeoutMs=timeout_ms, paramsJSON=json.dumps(params))
        node_sockets[-1].send(json.dumps(dict(type="event", event="node.invoke.request", payload=request)))

    def expect_failure(identifier, code):
        result = results.get(timeout=5)
        assert result["id"] == identifier and not result["ok"] and result["error"]["code"] == code, result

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
                        if reject_once.is_set():
                            reject_once.clear()
                            ws.send(json.dumps(dict(type="res", id=frame["id"], ok=False,
                                                    error=dict(code="PAIRING_REJECTED", message="Fixture offline"))))
                            rejected.set()
                            continue
                        if "bootstrapToken" in params["auth"]:
                            auth["deviceTokens"] = [dict(role="operator", deviceToken="fixture-operator",
                                                         scopes=["operator.read", "operator.write", "operator.talk"])]
                    else:
                        assert params["auth"] == {"deviceToken": "fixture-operator"}
                    payload = dict(type="hello-ok", protocol=4, auth=auth)
                elif method == "agents.list":
                    payload = dict(defaultId="home", agents=[dict(id="home", name="Home"), dict(id="studio", name="Studio")])
                elif method == "node.invoke.result":
                    if params["id"] == "device-check":
                        assert params["ok"]
                        info = json.loads(params["payloadJSON"])
                        assert set(info) == {"platform", "app", "model", "session", "talk"}
                        assert isinstance(info["talk"], list)
                        assert info["platform"] == "android" and info["app"] == "AgentOnDemand"
                        received_info.set()
                    else:
                        results.put(params)
                    payload = {}
                elif method == "talk.session.create":
                    assert args.voice and params["sessionKey"] == key
                    sessions.append(key)
                    closed.clear()
                    payload = dict(sessionId="fixture-voice", model="gpt-live-1", provider="openai",
                                   audio=dict(inputEncoding="pcm16", inputSampleRateHz=24000,
                                              outputEncoding="pcm16", outputSampleRateHz=24000))
                elif method == "talk.session.appendAudio":
                    assert params["sessionId"] == "fixture-voice"
                    frames.append(len(base64.b64decode(params["audioBase64"])))
                    payload = {}
                elif method == "talk.session.acknowledgeMark":
                    assert params["markName"] == "fixture-playback" and not played.is_set()
                    played.set()
                    payload = {}
                elif method == "talk.session.close":
                    closed.set()
                    payload = {}
                elif method == "chat.history":
                    assert params["sessionKey"] == key
                    history_sockets.append(ws)
                    payload = dict(sessionId="fixture", messages=history)
                elif method == "chat.send":
                    assert params["sessionKey"] == key and params["sessionId"] == "fixture"
                    sent_texts.append(params["message"])
                    if params["message"] == "Unconfirmed":
                        # Simulate a request lost before the gateway could acknowledge it.
                        continue
                    assert params["message"] == "Hello" and len(history) == 1
                    history.append(dict(role="user", content=params["message"]))
                    payload = dict(runId=params["idempotencyKey"], status="started")
                else:
                    raise AssertionError(method)
                ws.send(json.dumps(dict(type="res", id=frame["id"], ok=True, payload=payload)))
                if method == "connect" and params["role"] == "node":
                    if args.actions:
                        assert {"url.open", "maps.navigate", "workout.get", "weather.get",
                                "reminders.add", "app.launch"} <= set(params["commands"])
                        assert "shortcuts.run" not in params["commands"]
                    assert "device.status" in params["commands"]
                    node_sockets.append(ws)
                    request = dict(id="device-check", nodeId="test-node", command="device.info")
                    ws.send(json.dumps(dict(type="event", event="node.invoke.request", payload=request)))
                if method == "talk.session.create":
                    # Keep the socket up but the relay unready until the test releases it.
                    assert allow_ready.wait(20), "Voice test never released the handshake"
                    ws.send(json.dumps(dict(type="event", event="talk.event",
                                            payload=dict(type="ready", relaySessionId="fixture-voice"))))
                if method == "talk.session.appendAudio" and len(frames) == 1:
                    # Include one reply to check that the chime doesn't consume agent marks.
                    for event in [dict(type="transcript", role="assistant", text="Voice reply. Second sentence."),
                                  dict(type="audio", audioBase64=base64.b64encode(bytes(9600)).decode()),
                                  dict(type="mark", markName="fixture-playback")]:
                        ws.send(json.dumps(dict(type="event", event="talk.event",
                                                payload=dict(relaySessionId="fixture-voice",
                                                             talkEvent=dict(turnId="test-reply"), **event))))
                if method == "chat.send":
                    reply = "Reply received" if args.wear else "**Reply received**\n```swift\n  print(42)\n```"
                    if not args.wear:
                        streaming.append((ws, reply, payload["runId"]))
                        event = dict(state="delta", runId=payload["runId"], sessionKey=key,
                                     message=dict(role="assistant", content="**Partial reply**\n```swift\n  print(1)\n```"))
                        ws.send(json.dumps(dict(type="event", event="chat", payload=event)))
                        continue
                    history.append(dict(role="assistant", content=reply))
                    event = dict(state="final", runId=payload["runId"], sessionKey=key, message=history[-1])
                    ws.send(json.dumps(dict(type="event", event="chat", payload=event)))
        except ConnectionClosed:
            pass  # Force-stopping the app interrupts the gateway socket.

    def exercise_voice(nodes):
        def wait_for_audio(condition):
            deadline = time.monotonic() + 4
            while not condition() and time.monotonic() < deadline:
                time.sleep(0.05)
            assert condition(), ("Missing audio after ready", frames[-10:])

        def assert_silent():
            time.sleep(0.4)
            count = len(frames)
            time.sleep(0.5)
            assert len(frames) == count, "Mic data after release or mute"

        def mic(nodes, label):
            matches = [node for node in nodes if node.get("content-desc") == label]
            if not matches:
                # Some Android versions expose only the icon's text.
                target = {"Listening…": "Mute", "Muted": "Unmute", "Tap or hold to talk": "Talk"}.get(label)
                matches = [node for node in nodes if node.get("text") == target]
            assert matches, (label, [(n.get("text"), n.get("content-desc")) for n in nodes])
            x, y, right, bottom = map(int, re.findall(r"\d+", matches[0].get("bounds")))
            return (x + right) // 2, (y + bottom) // 2

        def reveal(nodes, title):
            if args.wear and find(nodes, title) is None:
                shell("input", "swipe", width // 2, height * 4 // 5, width // 2, height // 3, 350)
                return screen()
            return nodes

        if not args.wear:
            toolbar = [n for n in nodes if int(re.findall(r"\d+", n.get("bounds"))[1]) < height // 3]
            nodes = tap(toolbar, "Talk to Studio" if find(toolbar, "Talk to Studio") is not None else "Talk")
        automatic = "Auto" if args.wear else "Auto-send"
        nodes = tap(reveal(nodes, automatic), automatic)
        nodes = tap(nodes, automatic + " ✓")
        assert find(nodes, automatic) is not None
        nodes = tap(reveal(nodes, "Live"), "Live")
        assert find(nodes, "Listening…") is not None and len(sessions) == 1 and not frames, (
            "Live should listen before ready", len(frames), [n.get("text") for n in nodes if n.get("text")])
        assert b"AgentVoiceService" in shell("dumpsys", "activity", "services", package)
        allow_ready.set()
        wait_for_audio(lambda: sum(frames) >= 48000)
        assert frames[0] == 9600, ("Expected buffered Live audio before new 40 ms frames", frames[:5])
        assert played.wait(4), "Missing acknowledgement after agent playback"
        nodes = screen()
        if not args.wear:
            assert find(nodes, "Voice reply.") is not None and find(nodes, "Second sentence.") is not None
        shell("input", "tap", *mic(nodes, "Listening…"))
        nodes = screen()
        assert find(nodes, "Muted") is not None
        assert_silent()
        shell("input", "tap", *mic(nodes, "Muted"))
        nodes = screen()
        assert find(nodes, "Listening…") is not None
        nodes = tap(reveal(nodes, "End Live"), "End Live")
        assert closed.wait(3)
        allow_ready.clear()
        count = len(frames)
        nodes = tap(reveal(nodes, "Live"), "Live")
        shell("input", "tap", *mic(nodes, "Listening…"))
        nodes = screen()
        assert find(nodes, "Muted") is not None and len(sessions) == 2
        allow_ready.set()
        assert_silent()
        nodes = tap(reveal(nodes, "End Live"), "End Live")
        assert closed.wait(3) and len(frames) == count, "Muted startup audio leaked to the gateway"
        print("PASS early Live audio, playback mark and mute during connection")
        allow_ready.clear()
        point = mic(nodes, "Tap or hold to talk")
        shell("input", "swipe", *point, *point, 1600)
        nodes = screen()
        assert find(nodes, "Sending…") is not None and len(sessions) == 3
        nodes = tap(nodes, "Cancel")
        allow_ready.set()
        assert find(nodes, "Tap or hold to talk") is not None
        time.sleep(0.5)
        assert len(frames) == count, "Cancelled turn reached the gateway"
        allow_ready.clear()
        for attempt in range(2):
            point = mic(nodes, "Tap or hold to talk")
            count = len(frames)
            shell("input", "swipe", *point, *point, 1600)
            nodes = screen()
            if attempt == 0:
                assert find(nodes, "Sending…") is not None and len(frames) == count
                allow_ready.set()
                nodes = screen()
            wait_for_audio(lambda: len(frames) > count and frames[-1] == 48000)
            assert_silent()
            assert len(frames[count:]) == 2, ("Expected one short recording and one second of silence", frames[count:])
        assert len(sessions) == 4, "Second hold should reuse the relay"
        print("PASS cancelled queued turn discarded and early release sent once")
        count = len(frames)
        shell("input", "tap", *mic(nodes, "Tap or hold to talk"))
        nodes = screen()
        assert find(nodes, "Tap to send") is not None and len(frames) == count, (
            "Tap should record locally", len(frames) - count,
            [(n.get("text"), n.get("content-desc"), n.get("bounds")) for n in nodes if n.get("text") or n.get("content-desc")])
        shell("input", "tap", *mic(nodes, "Tap to send"))
        nodes = screen()
        assert len(frames) > count and frames[-1] == 48000, ("Tap should send", len(frames) - count)
        nodes = tap(reveal(nodes, "End session"), "End session")
        assert closed.wait(3)
        if not args.wear:
            nodes = tap(nodes, "Close")
        return nodes

    def studio(nodes):
        for _ in range(3):
            if find(nodes, "Studio") is not None:
                break
            shell("input", "swipe", width // 2, height // 4, width // 2, height * 3 // 4, 380)
            nodes = screen()
        if not args.wear and len(history) == 1:
            nodes = enter(nodes, "Chats and agents", "sTuD")
            assert find(nodes, "Studio") is not None and find(nodes, "Home") is None
            nodes = tap(nodes, "Clear")
            assert find(nodes, "Home") is not None
            nodes = enter(nodes, "Chats and agents", "NoMatch")
            assert find(nodes, "No matching chats or agents") is not None
            nodes = tap(nodes, "Clear")
            print("PASS inbox search, case-insensitive agent match, empty results and reset")
        nodes = tap(nodes, "Studio")
        if args.wear:
            assert find(nodes, "Tap or hold to talk") is not None
            if args.voice and not sessions:
                nodes = exercise_voice(nodes)
                print("PASS standalone Wear OS Live, mute, hold, tap-to-send, reuse and end")
            if find(nodes, "Chat") is None:
                shell("input", "swipe", width // 2, height * 4 // 5, width // 2, height // 4, 380)
                nodes = screen()
            nodes = tap(nodes, "Chat")
        assert find(nodes, "Welcome to Studio") is not None or (args.wear and len(history) == 3)
        return nodes

    if args.actions:
        nodes = tap(nodes, "Settings")
        assert sum(n.get("text") == "Allow automatically" for n in nodes) >= 2, "Expected automatic defaults"
        for title, mode in [("Open web link", "Ask every time"), ("Open directions", "Disabled")]:
            label = find(nodes, title)
            assert label is not None, [n.get("text") for n in nodes if n.get("text")]
            _, y, _, bottom = map(int, re.findall(r"\d+", label.get("bounds")))
            shell("input", "tap", width * 3 // 4, (y + bottom) // 2)
            nodes = tap(screen(), mode)
            assert find(nodes, mode) is not None
        print("PASS automatic app action defaults and individual settings")
        nodes = tap(nodes, "Chats")
    nodes = tap(nodes, "Gateway setup")
    if not args.wear:
        assert find(nodes, "Connect as Node") is not None and find(nodes, "Idle") is not None, "Use a fresh install"
    reverse = ["adb", "-s", serial, "reverse"]
    with serve(gateway, "127.0.0.1", 0) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        port = server.socket.getsockname()[1]
        device_port = int(subprocess.check_output(reverse + ["tcp:0", f"tcp:{port}"]))
        try:
            setup = dict(url=f"ws://127.0.0.1:{device_port}", bootstrapToken="fixture")
            code = base64.urlsafe_b64encode(json.dumps(setup).encode()).decode().rstrip("=")
            nodes = enter(nodes, "Setup code" if args.wear else "Or paste setup code", code)
            nodes = studio(tap(nodes, "Apply code" if args.wear else "Apply Setup Code"))
            assert received_info.wait(3), "No device.info response over node.invoke"
            print("PASS Android device.info over node.invoke")
            if not args.wear:
                privacy = tap(nodes, "Saved chat")
                assert find(privacy, "Chat privacy") is not None
                assert any("Incognito" in n.get("text", "") for n in privacy)
                assert find(privacy, "Open Control UI") is None, "No browser handoff for a cleartext gateway"
                nodes = tap(privacy, "Close")
                assert find(nodes, "Welcome to Studio") is not None
                print("PASS saved chat privacy notice and cleartext gateway restriction")
            if args.actions:
                request_action("weather", "weather.get")
                expect_failure("weather", "PERMISSION_DENIED")
                request_action("unselected", "app.launch", package="com.example.unselected")
                expect_failure("unselected", "PERMISSION_DENIED")
                request_action("add", "reminders.add", title="Fixture reminder")
                added = results.get(timeout=5)
                assert added["id"] == "add" and added["ok"], added
                print("PASS opt-in weather, selected app restriction and automatic local reminder")
                request_action("off", "maps.navigate", destination="Union Station")
                expect_failure("off", "PERMISSION_DENIED")
                request_action("invalid", "url.open", url="tel:000")
                expect_failure("invalid", "INVALID_PARAMS")
                request_action("preview", "url.open", url="https://example.org/preview")
                nodes = screen()
                assert find(nodes, "Allow once") is not None and results.empty(), (
                    [n.get("text") for n in nodes if n.get("text")], list(results.queue))
                assert any("https://example.org/preview" in n.get("text", "") for n in nodes)
                request_action("busy", "url.open", url="https://example.org/second")
                expect_failure("busy", "BUSY")
                nodes = tap(nodes, "Decline")
                expect_failure("preview", "USER_DENIED")
                print("PASS Android action permissions, link validation, preview and decline")
            if not args.wear:
                assert find(nodes, "Talk to Studio") is not None or find(nodes, "Talk") is not None
            nodes = enter(nodes, "Message", "Hello")
            nodes = tap(nodes, "Send")
            if not args.wear:
                assert find(nodes, "Partial reply") is not None and find(nodes, "  print(1)") is not None
                ws, reply, run = streaming.pop()
                history.append(dict(role="assistant", content=reply))
                event = dict(state="final", runId=run, sessionKey=key, message=history[-1])
                ws.send(json.dumps(dict(type="event", event="chat", payload=event)))
                nodes = screen()
                assert find(nodes, "Partial reply") is None
                print("PASS streamed Markdown and code replaced by final reply")
            assert find(nodes, "Reply received") is not None
            if not args.wear:
                for label in ["swift", "Copy code", "  print(42)"]:
                    assert find(nodes, label) is not None, label
                print("PASS inline markdown and code block with exact indentation")
            if args.voice and not args.wear:
                exercise_voice(nodes)
                print("PASS full-screen Live, mute, hold, tap-to-send, reuse and end")
            request_action("status-check", "device.status")
            result = results.get(timeout=5)
            assert result["id"] == "status-check" and result["ok"], result
            status = json.loads(result["payloadJSON"])
            assert set(status) <= {"platform", "app", "talk", "telegram", "battery"}
            assert set(status["telegram"]) == {"auth", "connection", "build"}
            assert isinstance(status["talk"], list) and len(status["talk"]) <= 5
            if args.voice:
                assert any(any(step.startswith("ready +") for step in session["steps"])
                           for session in status["talk"]), status["talk"]
            print("PASS Android device.status with bounded Talk and Telegram diagnostics")
            if not args.wear and not args.actions:
                for command in ["heart.get", "steps.get", "sleep.get", "workout.get"]:
                    request_action(command, command)
                    result = results.get(timeout=8)
                    assert result["id"] == command and not result["ok"], command
                    assert result["error"]["code"] in {"UNAVAILABLE", "PERMISSION_DENIED"}, command
                    assert "payloadJSON" not in result
                print("PASS no health payload over gateway with Health Connect permissions denied")
            if not args.wear:
                nodes = enter(screen(), "Message", "Unconfirmed")
                nodes = tap(nodes, "Send")
                assert find(nodes, "Thinking…") is not None
                nodes = enter(nodes, "Message", "KeepDraft")
                before = history_sockets[-1]
                shell("input", "keyevent", "KEYCODE_HOME")
                deadline = time.monotonic() + 8
                while before.protocol.close_code is None and time.monotonic() < deadline:
                    time.sleep(0.1)
                assert before.protocol.close_code is not None, "Text socket remained open after Home"
                assert node_sockets[-1].protocol.close_code is None, "Node should stay connected"
                history.append(dict(role="assistant", content="Added while away"))
                shell("am", "start", "-W", "-a", "android.intent.action.MAIN",
                      "-c", "android.intent.category.LAUNCHER", "-f", "0x10200000",
                      "-n", package + "/agent.on.demand.android.MainActivity")
                nodes = screen()
                assert find(nodes, "Added while away") is not None, [n.get("text") for n in nodes if n.get("text")]
                assert find(nodes, "KeepDraft") is not None
                assert history_sockets[-1] is not before and sent_texts == ["Hello", "Unconfirmed"]
                assert find(nodes, "Unconfirmed") is not None
                nodes = tap(nodes, "Append to draft")
                assert any(n.get("class") == "android.widget.EditText" and
                           n.get("text", "").split() == ["KeepDraft", "Unconfirmed"] for n in nodes), [
                               n.get("text") for n in nodes if n.get("text")]
                assert sent_texts == ["Hello", "Unconfirmed"]
                print("PASS background socket closed, node retained, history refreshed and both drafts recovered without replay")
                if not args.voice and not args.actions:
                    reject_once.set()
                    previous = history_sockets[-1]
                    node_sockets[-1].close()
                    assert rejected.wait(12), "No reconnect handshake after simulated outage"
                    nodes = screen()
                    assert find(nodes, "Fixture offline") is not None, [n.get("text") for n in nodes if n.get("text")]
                    nodes = tap(nodes, "Reconnect")
                    assert history_sockets[-1] is not previous and find(nodes, "Added while away") is not None
                    assert any(n.get("text", "").split() == ["KeepDraft", "Unconfirmed"] for n in nodes)
                    assert sent_texts == ["Hello", "Unconfirmed"]
                    print("PASS Reconnect restarted the rejected node and reloaded the open conversation without replay")
            assert find(studio(launch()), "Reply received") is not None
            if args.actions:
                request_action("still-off", "maps.navigate", destination="Union Station")
                expect_failure("still-off", "PERMISSION_DENIED")
                request_action("persisted", "url.open", url="https://example.org/")
                nodes = screen()
                assert find(nodes, "Allow once") is not None, (
                    "No prompt after cold launch", [n.get("text") for n in nodes if n.get("text")], list(results.queue))
                shell("input", "keyevent", "KEYCODE_BACK")
                expect_failure("persisted", "USER_DENIED")
                request_action("expire", "url.open", timeout_ms=350, url="https://example.org/timeout")
                expect_failure("expire", "APPROVAL_TIMEOUT")
                assert find(screen(), "Allow once") is None
                request_action("background", "url.open", url="https://example.org/background")
                assert find(screen(), "Allow once") is not None
                shell("input", "keyevent", "KEYCODE_HOME")
                expect_failure("background", "FOREGROUND_REQUIRED")
                print("PASS saved modes, Back dismissal, timeout and background cancellation")
            retries = 2 if not (args.wear or args.voice or args.actions) else 0
            assert node_logins == [{"bootstrapToken": "fixture"}] + [{"deviceToken": "fixture-node"}] * (1 + retries), node_logins
            assert len(history) == (3 if args.wear else 4) and sent_texts == (["Hello"] if args.wear else ["Hello", "Unconfirmed"])
            print("PASS gateway pairing, direct chat, saved grants and history after cold launch")
        finally:
            shell("am", "force-stop", package)
            subprocess.run(reverse + ["--remove", f"tcp:{device_port}"], check=True)
            server.shutdown()


nodes = launch()
assert find(nodes, "Gateway setup") is not None, "Chats should offer gateway setup on first launch"
assert find(nodes, "Connect Telegram") is not None, "Telegram must be optional"
assert find(nodes, "missing icon") is None, "Use icons supported by Skip on the gateway screen"
width, height = map(int, re.findall(rb"(\d+)x(\d+)", shell("wm", "size"))[-1])
if args.gateway:
    gateway_test(nodes)
    raise SystemExit(0)
# The Android share sheet must never route shared text as a command.
share = ["am", "start", "-W", "-a", "android.intent.action.SEND", "-t", "text/plain",
         "-p", package, "--el", "telegram.chat", "123", "--es", "android.intent.extra.TEXT"]
shell("am", "force-stop", package)
shell(*share, "SharedOne")
nodes = screen()
assert find(nodes, "Choose a Telegram chat to review") is not None
assert find(nodes, "SharedOne") is not None and find(nodes, "Add to draft") is None
shell(*share, "SharedTwo")
nodes = screen()
assert find(nodes, "SharedOne") is not None
nodes = tap(nodes, "Dismiss share")
assert find(nodes, "SharedTwo") is not None and find(nodes, "SharedOne") is None
nodes = tap(nodes, "Dismiss share")
assert find(nodes, "SharedTwo") is None and find(nodes, "Gateway setup") is not None
print("PASS cold and warm shared text review, ordering and dismissal")
for tab, title in [("Talk", "Tap or hold to talk"), ("Chats", "Gateway setup"),
                   ("Connect Telegram", "Sign in to Telegram"), ("Settings", "Agent May Access")]:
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
for name in ["Heart rate", "Steps", "Sleep", "Workouts"]:
    assert name + " — Not allowed" in summary, "Use a Health Connect emulator with all access denied"
assert find(nodes, "Choose access") is not None
tap(nodes, "Close")
print("PASS Health Connect denied access summary")

# The home widget and Quick Settings tile use the same explicit launch intent.
shell("am", "force-stop", package)
shell("am", "start", "-W", "-a", "agent.on.demand.android.OPEN_VOICE",
      "-n", package + "/agent.on.demand.android.MainActivity")
nodes = screen()
assert find(nodes, "Tap or hold to talk") is not None
assert b"AgentVoiceService" not in shell("dumpsys", "activity", "services", package)
print("PASS voice shortcut opens controls without starting the microphone service")
