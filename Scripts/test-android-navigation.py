"""Smoke test a signed-out AgentOnDemand debug install on a dedicated emulator."""
import argparse
import re
import subprocess
import time
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--serial", required=True)
serial = parser.parse_args().serial
if not re.fullmatch(r"emulator-\d+", serial):
    parser.error("Use a disposable Android emulator")
package = "com.doctordurant.agentondemand.android"


def shell(*args):
    return subprocess.check_output(["adb", "-s", serial, "shell", *map(str, args)], timeout=25)


def screen():
    time.sleep(0.8)
    xml = shell("uiautomator dump /data/local/tmp/agent-nav.xml >/dev/null && cat /data/local/tmp/agent-nav.xml && rm /data/local/tmp/agent-nav.xml")
    return list(ET.fromstring(xml.split(b"</hierarchy>")[0] + b"</hierarchy>").iter("node"))


def find(nodes, label):
    return next((n for n in reversed(nodes) if label.casefold() in
                 (n.get("text", "").casefold(), n.get("content-desc", "").casefold())), None)


def tap(nodes, label):
    node = find(nodes, label)
    assert node is not None, f"Missing {label}"
    x, y, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
    shell("input", "tap", (x + right) // 2, (y + bottom) // 2)
    return screen()


shell("am", "force-stop", package)
shell("am", "start", "-W", "-n", package + "/agent.on.demand.android.MainActivity")
nodes = screen()
assert find(nodes, "Sign in to Telegram") is not None, "Use a signed-out emulator"
for tab, title in [("Voice", "Live Voice"), ("Node", "OpenClaw Node"),
                   ("Chats", "Sign in to Telegram"), ("Settings", "Agent May Access")]:
    nodes = tap(nodes, tab)
    assert find(nodes, title) is not None, f"{tab} did not show {title}"
    print("PASS", tab, flush=True)

width, height = map(int, re.findall(rb"(\d+)x(\d+)", shell("wm", "size"))[-1])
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
