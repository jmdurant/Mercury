# AgentOnDemand

**An OpenClaw client for standalone Apple Watch, iPhone and Android, with optional Telegram messaging.**

AgentOnDemand (formerly ClawWatch) grew out of [Mercury](https://github.com/mercurytelegram/Mercury), a standalone Telegram client for Apple Watch. Each device can connect directly to an OpenClaw gateway for text chat, voice and device tools. The Watch can run independently of the iPhone.

## First connection

1. Start a gateway reachable from the device. Prefer `wss://`, which is required for remote access. On trusted private Wi-Fi you can use `ws://` with [limited pairing permissions](https://docs.openclaw.ai/cli/qr). A gateway bound only to loopback needs a reachable proxy or tunnel before another device can connect.
2. Generate a fresh [mobile setup code](https://docs.openclaw.ai/cli/qr) for each device. Keep it private.
   - **Standalone Watch** — Open **Gateway setup** and enter the output of `openclaw qr --setup-code-only`. Alternatively, choose **Find on Wi-Fi** or enter the address and gateway token. Review the addresses and use **Save and connect** for manual setup. You can leave the local address empty for a tunnel.
   - **iPhone** — Run `openclaw qr` on the gateway and tap **Scan gateway QR**. Code entry, Wi-Fi discovery and manual setup are available on the same screen.
   - **Watch with an iPhone** — On the iPhone, open the gear and choose **Scan gateway QR for Watch**. Scan a second, fresh gateway code and open the Watch app promptly. The phone queues the code over WatchConnectivity. The Watch pairs directly under its own identity.
   - **Android** — Open **Node** and scan the gateway QR or paste a setup code. You can also use local discovery or manual connection.
3. If approval is pending, review `openclaw devices list` on the gateway. Verify the device and requested access, then run `openclaw devices approve <requestId>` with the full ID. If commands need separate approval, check `openclaw nodes pending` and use `openclaw nodes approve <nodeRequestId>` for the matching command request. [Device approvals](https://docs.openclaw.ai/cli/devices) and [node approvals](https://docs.openclaw.ai/cli/nodes) have distinct IDs.
4. Choose an agent under **Message an agent** for direct text chat, or open **Talk to agent** (Android **Voice**). The gateway must authorize the relevant operator scopes. If the code only grants node access, pair with a fresh code that includes operator access or enter a gateway token in **Gateway setup**.

### Text and voice sessions

Direct text uses [OpenClaw WebChat](https://docs.openclaw.ai/web/webchat) over an operator socket. It loads up to 60 recent messages through `chat.history`, submits text with `chat.send` and displays streaming replies. Each named agent uses a stable `agent:<id>:agentondemand-chat` session across devices. Text history stays on the gateway, separate from voice and Telegram. Reconnecting reloads history without resending an interrupted message.

### Optional Telegram sign-in

Open **Telegram** on the phone or **Connect Telegram** on the Watch. Use a phone number, or on Apple devices scan the displayed Telegram QR using an existing Telegram session on another device. On the Watch, phone number entry is under **Info**. The [Telegram login QR](https://core.telegram.org/api/qr-login) is separate from the gateway setup QR.

> This is a personal fork under DoctorDuRant LLC. For the original standalone watch client, see the [upstream Mercury project](https://github.com/mercurytelegram/Mercury). Credits to the original authors are at the bottom.

---

## What's in this fork

- **Shared Apple engine.** The watchOS app and a new iPhone app (`ClawWatch iOS`) are built on the same TDLib service core — messaging, health/status, the agent logic — with per-platform UI on top.
- **A companion + standalone watch.** The watch app installs on its own *and* pairs with the phone, so it can relay through the phone when nearby and run independently otherwise.
- **Direct OpenClaw chat**, live voice and device tools, plus Telegram `#`-commands.
- **Remote access without a VPN** via Cloudflare Tunnel — so the standalone watch can reach a private gateway from anywhere.
- A trust layer (per-category consent, a command token, rate limiting, an audit log) over all of it.

---

## Architecture

```
                    ┌──────────────── your devices ────────────────┐
                    │                                               │
   Apple Watch  ────┤  shared TDLib service core (messaging,        │
   (standalone +    │  health/status, agent logic, PTT, voice)      │
    companion)      │                                               │
                    │        per-platform UI on top                 │
   iPhone       ────┤                                               │
   (ClawWatch iOS)  └───────────────────────────────────────────────┘
        │  │  │
        │  │  └── Live voice ....... OpenClaw Talk relay, or custom voice server
        │  └───── OpenClaw node .... wss:// → OpenClaw gateway (structured tools)
        └──────── Telegram ......... Telegram's servers (optional)

              off-network: gateway + voice exposed via Cloudflare Tunnel
```

OpenClaw uses separate node and operator connections. The node receives tool requests. Operator connections handle agent discovery, direct messages and Talk. Telegram can operate independently of the gateway.

---

## The apps

### Apple Watch app — standalone + companion

The full Mercury watch client (messaging, secret chats, complications, Siri, notifications — see **Messaging** below) plus this fork's additions: the agent channel, walkie-talkie, disappearing messages, live voice, and a standalone OpenClaw node. It runs on its own on a cellular watch and, when paired, is the companion of the iPhone app.

### iPhone app — `ClawWatch iOS`

A native iOS app on the same shared core. It embeds the watch app as its companion (so the two share a WatchConnectivity link) while the watch stays independently installable.

iOS-specific capabilities:

- **Push notifications** with inline quick-reply, mark-as-read, and open-link actions; APNs registered with Telegram.
- **CallKit + PushKit VoIP** — native incoming-call UI mapped to TDLib call signaling.
- **Live Activities & Dynamic Island** — a call activity; plus a home-screen unread widget.
- **Notification Service** and **Share** extensions.
- **Photo send** (system photo picker), **App Intents / Siri Shortcuts**, background refresh (`BGTaskScheduler`), HealthKit.
- **Walkie-talkie**, **disappearing messages**, the **agent settings** screen, the **OpenClaw node**, and **live voice**.

---

## Messaging

Real-time text; voice notes (waveform + OGG Opus); photos with captions (send on iPhone); inline video/GIF/video-note playback; stickers (WebP + Lottie); reactions; replies; system-share of messages/media/locations; message info; delete for self/everyone; tappable URLs, Apple Music links, phone numbers, and addresses (open in Maps).

- **Disappearing messages** — per-chat auto-delete timer (Off / 1 Day / 1 Week / 1 Month), on both watch and iPhone.
- **Walkie-talkie (push-to-talk)** — hold to record a voice note, release to send; designated chats auto-play incoming voice notes. On the watch, **Lift to Speak** uses the wrist gesture (raise to record, lower to send) and holds the connection with an extended runtime session.
- **Secret chats** (end-to-end encrypted), **location sharing**, **contacts / new chats**, **chat folders**, pin/mute, read receipts, unread badges, **global + in-chat search**.
- **Siri & Shortcuts**, **watch-face complications**, **notifications** with smart link actions, **double-tap** gesture, account/session management, block/report, background sync, haptics.

---

## The AI agent channel

For the optional Telegram integration, mark a chat as an assistant chat using the brain icon. Direct OpenClaw connections work without designating a Telegram chat.

### 1. Telegram `#`-commands

Works anywhere with internet, no gateway needed. Natural-language queries ("what's your heart rate?") also work. Silent `#`-commands suppress the notification and reply in place.

**Read / status:** `#status` `#json` `#capabilities` `#session` `#health` `#heart` `#steps` `#rings` `#o2` `#sleep` `#workout` `#calendar` `#weather` `#music` `#battery` `#focus` `#noise` `#temp` `#vo2` `#speed` `#distance` `#respiratory` `#reminder` `#altitude`

- `#json` — a parseable JSON status snapshot (instead of prose)
- `#capabilities` — what this device can sense/do right now, plus the command list
- `#session` — the device's stable session id

**Act (actuators):** `#navigate <place>` · `#directions <place>` · `#play <song>` (opens Apple Music) · `#remind <text>` (iOS) · `#call <name>` · `#open <url>`

**Interrupt:** `#alert <text>` — a critical notification that bypasses silent/Focus · `#notify <text>` — time-sensitive

`#help` lists everything.

### 2. OpenClaw node — the structured tool channel

The phone (and the watch) register as first-class **OpenClaw nodes**, so the agent queries the device directly as JSON — no chat round-trip. Implemented to OpenClaw's real node protocol: a persistent Curve25519/Ed25519 device identity, a v3-signed connect over the gateway WebSocket, and `node.invoke` handling.

Node commands: `battery.get` `location.get` `health.snapshot` `device.info` `heart.get` `steps.get` `sleep.get` `workout.get` `calendar.get` `weather.get` `system.notify` — plus **watch-only sensors relayed from the phone over WatchConnectivity**: `watch.heart` `watch.temp` `watch.o2` `watch.rings` `watch.health`.

Gateway addresses sync through iCloud as defaults for a new Apple device. A device with a saved route keeps its own addresses and reconnect preference. Direct pairing grants and device identities stay local. Saved gateway credentials are tied to the selected addresses. Review both addresses before saving because changing either clears the credential fields. Disconnect disables automatic reconnection on that device.

### 3. Live voice

Choose **OpenClaw Talk** (default) or **Custom voice server** in Agent settings on iPhone, the Live Voice screen, or Live voice settings on Watch. Settings sync through iCloud; changing the service does not erase the custom server configuration.

OpenClaw Talk streams 24 kHz PCM16 audio through the Gateway WebSocket. OpenClaw owns GPT-Live conversation, interruptions, agent delegation, and saved transcripts. The app provides microphone capture, echo cancellation, playback acknowledgements, and live captions. No separate voice server, voice hostname, or OpenAI credential on the device is needed. Selected agents use a stable `agent:<id>:clawwatch-voice` session, separate from Telegram history; with no selection the Gateway chooses its default session.

The conversation model can follow the Gateway settings, explicitly use **GPT-Live · ChatGPT first** (`gpt-live-1-codex`), or use **GPT-Live · API** (`gpt-live-1`). The ChatGPT route can fall back to paid API authentication when OAuth is unavailable. Gateway defaults prefer an available configured Platform credential over ChatGPT sign-in. Account/model access remains subject to the Gateway's provider configuration.

**Local Nemotron (rc-voice)** uses a self-hosted realtime voice provider, `rc-voice`, registered on the Gateway by an OpenClaw plugin. A local Nemotron VoiceChat engine hears and speaks, and the OpenClaw agent answers. With this provider the Gateway leaves the agent consult to the client. The app runs `openclaw_agent_consult` itself: it starts the run with `talk.client.toolCall`, waits for the run's final chat message (up to 120 seconds) and returns the answer with `talk.session.submitToolResult`. Other provider tool calls are refused. This option also requests `operator.read` to receive chat events, so the Gateway asks you to approve the device again the first time you use it.

Native Talk stays connected until you end it by default. Optional auto-stop has its own setting, so the custom server's previous silence timeout does not cut off a new GPT-Live conversation. With the OpenAI provider the client supports these two GPT-Live models; an older GA Realtime model selected on the Gateway produces an actionable error instead of starting a call without agent-tool support.

Both devices use Gateway relay over WebSocket, including through Cloudflare. This is separate from upstream OpenClaw's direct-UDP Watch media implementation. Start calls with the app visible. Physical-device audio, cellular handoff, and wrist-down operation still need validation. System PTT transmission remains available; background reception requires server APNs integration and is not provided by this relay.

### Trust & consent (applies to all of the above)

- **Per-category consent** — grant the agent Health / Location / Calendar / Media / Actions independently. Enable Health in Agent settings on each device to request Health access. Existing saved choices are preserved.
- **Command token** — an optional shared secret; commands must be sent as `#<token> <cmd>` or they're ignored.
- **Rate limiting** and a reviewable **audit log** of every agent query.
- **Interactive buttons** — inline keyboards on agent messages route taps back (callback / URL).
- **Proactive context** (iOS) — pushes "Arrived at / Left <place>" to assistant chats on location visits.

Configure it all in **Agent settings**.

---

## Server setup

The server side runs wherever OpenClaw runs — **Windows, Linux, or macOS**. None of it is Mac-only.

### OpenClaw gateway (the node channel)

```bash
npm install -g openclaw
openclaw gateway          # WebSocket server on 127.0.0.1:18789
```

Minimal `~/.openclaw/openclaw.json` — set a token and allowlist ClawWatch's node commands:

```json
{
  "gateway": {
    "mode": "local",
    "bind": "loopback",
    "port": 18789,
    "auth": { "mode": "token", "token": "<your-token>" },
    "nodes": {
      "allowCommands": [
        "battery.get", "location.get", "health.snapshot", "device.info",
        "heart.get", "steps.get", "sleep.get", "workout.get",
        "calendar.get", "weather.get", "system.notify",
        "watch.heart", "watch.temp", "watch.o2", "watch.rings", "watch.health"
      ]
    }
  }
}
```

You also need a model/LLM configured in OpenClaw for the agent to *use* the node. See [First connection](#first-connection) for device and tool approvals.

### OpenClaw Talk setup

Use a current OpenClaw Gateway with GPT-Live and the Talk relay API (the client contract was checked against **v2026.10.3**). Enable the bundled OpenAI provider and configure its credentials on the Gateway. For ChatGPT sign-in, use `openclaw models auth login --provider openai`; for the public API, configure an OpenAI Platform API key there.

Merge this into your existing Gateway configuration:

```json
{
  "talk": {
    "realtime": {
      "provider": "openai",
      "mode": "realtime",
      "transport": "gateway-relay",
      "brain": "agent-consult"
    }
  }
}
```

For **Local Nemotron (rc-voice)**, install the rc-voice OpenClaw plugin on the Gateway and set `talk.realtime` to `{"provider": "rc-voice", "transport": "gateway-relay", "brain": "agent-consult"}`. The plugin needs a reachable rc-voice daemon. Watches without Tailscale need a Gateway URL they can reach directly, such as a Cloudflare Tunnel. If the tunnel reaches the Gateway through a local proxy, list that proxy in `gateway.trustedProxies` so the Gateway treats tunnel clients as remote.

With no model pin, OpenClaw selects the GPT-Live route from its configured credentials. The app's explicit model choices override that selection for a call. Provider-specific voices can be configured on the Gateway. See [OpenClaw's voice authentication documentation](https://docs.openclaw.ai/providers/openai/voice-and-speech).

The app uses [operator access returned during setup](https://docs.openclaw.ai/gateway/protocol/handshake) when its scopes permit Talk. A raw gateway token is a fallback for manual setup. Each Watch needs its own approval. **Re-pair voice access** clears the cached Talk token and retries with available operator credentials.

### Custom live-voice server (optional)

A WebSocket server (derived default `:8795`, or an explicit saved endpoint) that turns audio into agent turns and back. Select **Custom voice server** to expose its saved local/remote endpoint and token fields. Its contract:

| | |
|---|---|
| Transport | WebSocket, binary frames |
| Device → server | 16 kHz · mono · signed 16-bit LE PCM |
| Server → device | 24 kHz · mono · signed 16-bit LE PCM |
| Query params | `?token=<token>&device=<watch\|phone>&agent=<id>` (the app appends these) |
| Turn-taking | server owns barge-in (`CW_BARGE_IN=1`; the app does echo cancellation) |

Inside it: Whisper (STT) → the OpenClaw agent → TTS (local MLX/Chatterbox for ~free, or a hosted voice). [openclaw-voice](https://github.com/Purple-Horizons/openclaw-voice) provides most of this. See [`docs/`](docs) if present, or the voice server's own README.

---

## Remote access with Cloudflare Tunnel

On the LAN the apps hit the gateway's local IP. Off-network, the standalone watch **cannot** join a Tailscale tailnet — but it *can* make a normal outbound `wss://` connection to a public hostname. OpenClaw Talk needs only the Gateway hostname through Cloudflare Tunnel. Add the separate voice hostname if you also use the custom server.

### On the server

Use [`deploy/cloudflared-config.example.yml`](deploy/cloudflared-config.example.yml):

```bash
cloudflared tunnel login
cloudflared tunnel create clawwatch
# copy the example config to ~/.cloudflared/config.yml, fill in the UUID + hostnames
cloudflared tunnel route dns clawwatch gateway.example.com
# Optional, for the custom voice server:
cloudflared tunnel route dns clawwatch voice.example.com
cloudflared tunnel run clawwatch
# Cloudflare dashboard → Network → enable WebSockets
```

`cloudflared` runs on the box and reaches the services over loopback, so nothing binds `0.0.0.0` and no ports are opened. TLS is terminated at Cloudflare's edge, giving you `wss://` for free.

### In the app

In **Gateway setup**, enter the gateway address. For a custom voice service, use **Agent settings** for voice URLs.

- Node gateway: `wss://gateway.example.com`
- Custom voice base URL (optional): `wss://voice.example.com`

**No Cloudflare API keys are ever needed in the app** — it just connects to a URL. Two options for auth:

- **Plain tunnel** — Gateway token + device pairing authorize node and Talk connections; the custom server uses its separate `?token=`. Nothing Cloudflare-specific in the app.
- **Cloudflare Access** — generate a Zero Trust *service token* and enter its two values (`CF-Access-Client-Id` / `CF-Access-Client-Secret`) in **Gateway setup**. The app adds these headers to secure gateway connections. Leave both blank for a plain tunnel.

Use a **named** tunnel with a stable hostname so that saved addresses continue to work on the Watch.

---

## Building the apps (Xcode / macOS)

The apps build with Xcode on macOS. Targets: **ClawWatch iOS** (iPhone app, embeds the watch app) and **Mercury Watch App** (watchOS).

### 1. Telegram API credentials

Get an **API ID** and **API Hash** from [my.telegram.org](https://my.telegram.org) ([docs](https://core.telegram.org/api/obtaining_api_id)).

Copy `Mercury Watch App/Utils/Services/SecretService-sample.swift` to `SecretService.swift` (it's gitignored), rename the enum to `SecretService`, and fill in your `apiId` / `apiHash`.

### 2. Signing & identifiers

Set your own team and bundle IDs. This fork uses (team `ADVQS8RXPZ`, DoctorDuRant LLC):

| Target | Bundle ID |
|---|---|
| iPhone app | `com.doctordurant.clawwatch.ios` |
| Watch app | `com.doctordurant.clawwatch.ios.watchkitapp` |
| Widget | `com.doctordurant.clawwatch.ios.widget` |
| Notification Service | `com.doctordurant.clawwatch.ios.notificationservice` |
| Share extension | `com.doctordurant.clawwatch.ios.share` |

Shared entitlements: App Group `group.com.doctordurant.clawwatch`, iCloud key-value store `<TEAM>.com.doctordurant.clawwatch.shared` (this is what syncs agent/voice config from phone to watch). Capabilities to enable per target: Push, HealthKit, Background Modes (audio/voip/fetch/remote-notification/location), App Groups, iCloud (key-value), Critical Alerts.

### 3. Build & run

Open `Mercury.xcodeproj`, select the **ClawWatch iOS** scheme (or **Mercury Watch App**), and build. First build resolves the Swift packages (TDLibKit and friends).

**Device builds (`xcodebuild`) need `EXCLUDED_ARCHS=armv7k`.** The iPhone app embeds the watch app, so a device build also compiles the watch slice; TDLib can't link the 32-bit `armv7k` (Series 3) architecture, and TDLibKit's package manifest still lists it. Pass the flag on the command line — it's the only place that reaches the Swift-package build (project/target settings don't propagate to SPM targets):

```bash
xcodebuild -project Mercury.xcodeproj -scheme "ClawWatch iOS" \
  -destination "id=<device-udid>" -allowProvisioningUpdates \
  EXCLUDED_ARCHS=armv7k build
```

Xcode GUI builds to a paired 64-bit watch don't hit this. Note also that the **Critical Alerts** entitlement is removed by default — it needs per-account approval from Apple; re-add `com.apple.developer.usernotifications.critical-alerts` once granted.

### 4. TestFlight archives

The App Store Connect listing is **AgentOnDemand AI**; the device display name is **AgentOnDemand**. Archive the **ClawWatch iOS** scheme with `EXCLUDED_ARCHS=armv7k`. Before exporting with the `app-store-connect` method, prepare the archive:

```bash
python3 Scripts/prepare-testflight-archive.py /path/to/AgentOnDemand.xcarchive
```

TDLib's packaged Watch framework declares watchOS 4 even when Xcode links its arm64 binary for watchOS 26. The script raises that framework's metadata to its actual binary minimum, checks it against the Watch app's deployment target, and restores the archive signatures. This prevents App Store Connect validation error 90208. Run it after each archive and before `xcodebuild -exportArchive`; it is safe to rerun.

---

## Testing gateway setup

Run `python3 Tests/AgentRegression/run.py` on macOS with Xcode installed. It runs AgentCore tests and the pairing, Watch, transport and voice regression checks.

Build an Android debug APK with `bash Scripts/build-android.sh`. The pinned Swift 6.4.1 Android toolchain uses SwiftPM’s native build engine for compatibility with SkipAndroidBridge.

On a fresh, disposable emulator with the debug APK installed, run the navigation check and then the pairing test. Replace `emulator-5554` with the emulator serial from `adb devices`. The navigation check expects Health Connect access to be denied. The pairing test needs Python `websockets` 13 or newer. It uses a loopback fixture, leaves the emulator paired to that fixture, and checks that a cold launch restores chat history without sending a second message.

```bash
python3 Scripts/test-android-navigation.py --serial emulator-5554
python3 Scripts/test-android-navigation.py --serial emulator-5554 --gateway
```

## Security

- TDLib database encrypted at rest with a Keychain-stored key; file protection on sensitive directories.
- Keychain-based credential storage (incl. the node's device identity key).
- Voice recordings deleted immediately after sending; release builds suppress sensitive logging.
- The agent channel is gated by consent, an optional token, rate limiting, and an audit log.
- Dependencies pinned; privacy manifest included. `SecretService.swift` and `.mcp.json` are gitignored (real credentials stay local).

---

## Credits

AgentOnDemand (formerly ClawWatch) is a fork of **[Mercury](https://github.com/mercurytelegram/Mercury)** by **Alessandro Alberti** ([@AlessandroAlberti](https://t.me/AlessandroAlberti)) and **Marco Tammaro** ([@MarcoTammaro](https://t.me/MarcoTammaro)) — the original standalone Apple Watch Telegram client. This fork adds the iPhone app, the AI agent channel, live voice, and the OpenClaw/Cloudflare integration.

Before opening a pull request, read the [contributor guidelines](CONTRIBUTING.md).
