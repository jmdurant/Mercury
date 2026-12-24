# AgentOnDemand

**An OpenClaw client for iPhone, Android phones, standalone Apple Watch and Wear OS, with optional Telegram messaging.**

AgentOnDemand (formerly ClawWatch) grew out of [Mercury](https://github.com/mercurytelegram/Mercury), a standalone Telegram client for Apple Watch. Each device can connect directly to an OpenClaw gateway for text chat, voice and device tools. Both watch apps can run independently of a phone.

## First connection

1. Start a gateway reachable from the device. Prefer `wss://`, which is required for remote access. On trusted private Wi-Fi you can use `ws://` with [limited pairing permissions](https://docs.openclaw.ai/cli/qr). A gateway bound only to loopback needs a reachable proxy or tunnel before another device can connect.
2. Generate a fresh [mobile setup code](https://docs.openclaw.ai/cli/qr) for each device. Keep it private.
   - **Standalone Apple Watch** — Open **Gateway setup** and enter the output of `openclaw qr --setup-code-only`. Alternatively, choose **Find on Wi-Fi** or enter the address and gateway token. Review the addresses and use **Save and connect** for manual setup. You can leave the local address empty for a tunnel.
   - **iPhone** — Run `openclaw qr` on the gateway and tap **Scan gateway QR**. Code entry, Wi-Fi discovery and manual setup are available on the same screen.
   - **Watch with an iPhone** — On the iPhone, open **Settings** and choose **Scan gateway QR for Watch**. Scan a second, fresh gateway code and open the Watch app promptly. The phone queues the code over WatchConnectivity. The Watch pairs directly under its own identity.
   - **Wear OS** — Choose **Gateway setup** on the watch and enter the output of `openclaw qr --setup-code-only`. You can also use **Find on Wi-Fi** or enter a URL and gateway token. Pair the watch separately from your phone.
   - **Android phone** — Open **Gateway setup** from Chats or Settings and scan the gateway QR or paste a setup code. You can also use local discovery or manual connection.
3. If approval is pending, review `openclaw devices list` on the gateway. Verify the device and requested access, then run `openclaw devices approve <requestId>` with the full ID. If commands need separate approval, check `openclaw nodes pending` and use `openclaw nodes approve <nodeRequestId>` for the matching command request. [Device approvals](https://docs.openclaw.ai/cli/devices) and [node approvals](https://docs.openclaw.ai/cli/nodes) have distinct IDs.
4. Choose an agent under **Agents** in **Chats**. On Apple Watch, use **Chat** for text and the waveform button to return to voice. The gateway must authorize the relevant operator scopes. If the code only grants node access, pair with a fresh code that includes operator access or enter a gateway token in **Gateway setup**.

### Chats, Talk and Settings

**Chats** opens first on every device. Connect either service to start. The inbox shows pinned conversations, OpenClaw agents and Telegram chats. Deleted or blocked accounts and chats marked as scam or fake by Telegram are grouped under **Filtered chats**. Chats with no readable name get a fallback label and stay visible unless explicitly flagged.

Apple Watch shows Telegram voice, photo and video captions in the conversation. Messages without Telegram formatting use inline Markdown and fenced code blocks. Both Apple clients preserve Telegram preformatted text. On iPhone and Android, eligible code blocks have a copy button.

Choose **Search messages** in chat settings on a phone, or **Search** on Apple Watch. Phones use Telegram’s chat index and its separate Secret Chat search. Watch scans a batch of up to 60 messages at a time without enabling a local message database. Choose **Search older messages** to continue. Search excludes disappearing messages and messages with spoilers. Edited previews are removed until a new search.

At the top of a Telegram conversation, use **Load older messages** on either phone or **Load more** on Apple Watch. **Retry history** resumes after an interrupted request. The app uses the oldest fetched message as its place in the conversation.

Open a message’s options and choose **Delete** to review the scopes Telegram allows. **Delete for Me** keeps the message for others. **Delete for Everyone** revokes it. All three apps recheck the selected permission before sending and wait for Telegram’s deletion update to remove the message.

Long-press an eligible message and choose **React** on either phone. On Apple Watch, double-tap a message to open its options. Choose an emoji to add it or choose a selected emoji to remove your reaction. The picker shows standard emoji available for that message and keeps your existing emoji removable. Paid and custom reactions are excluded.

Long-press an eligible Telegram message and choose **Reply** on iPhone or Android. Type a response or choose a quick reply. **Cancel reply** keeps the draft. If the original disappears, cancel the reply before sending separately. Apple Watch offers **Reply** in message options.

On iPhone and Android phones, the Telegram composer keeps typed text until Telegram accepts the send. On Apple Watch, a rejected text or reply can be retried with its original reply target. Choose **Later** and open **Unsent** in the same conversation to try again. These drafts stay in memory while the conversation is open. Telegram can still report a delivery failure after accepting a message. Look for **Not delivered** on the phone or the failure icon on the Watch before sending another copy.

On iPhone, Android and Apple Watch, choose **Photo** to review the recipient, picture and editable caption. The phones start with your current draft. The app sends a still JPEG up to 1600 pixels on the longest side and removes embedded location metadata. Canceling leaves your draft intact. Telegram controls which chats allow photo uploads and view-once messages.

Telegram text spoilers stay masked in the conversation and copied text. Hidden commands do not run. Tap **Reveal photo** to load a spoiler photo, or **Reveal video** on Apple Watch to open a hidden clip. Disappearing attachments stay out of the ordinary player.

To group a Telegram conversation with a gateway agent, open the Telegram conversation and choose **Inbox link** in the **•••** menu on iPhone or Apple Watch, or in chat settings on Android or Wear OS. On Android phones, you can also long-press a chat and choose **Inbox link**. Choose an available agent. The combined row opens Telegram, with a separate OpenClaw chat for the linked agent. On a watch, use the agent button to open voice controls and **Chat** to type. Unlinking restores the separate entries. Links are local to each device and gateway and clear on Telegram sign-out. Secret Chats and filtered chats cannot be linked.

An inbox link routes live voice to the agent and leaves Telegram command permissions unchanged. **Mark as agent** is a separate permission for incoming Telegram commands. Matching names or an existing voice preference never merge rows.

On phones, open **Talk** from an agent conversation or a linked Telegram chat for a full-screen microphone. The **Talk** tab uses the default agent. **Settings** contains gateway and Telegram account setup, permissions and voice configuration. On watches, agents open directly to voice, and Telegram remains available without a paired phone.

### Text and voice sessions

- **Message** sends text to the selected agent. On Apple Watch, **Chat** opens the text conversation.
- **Tap** the microphone to record one turn. Tap it again to send, or tap **Cancel** to discard it. The app keeps the recording in memory until you send. One recording can last up to a minute.
- **Hold** the same microphone, wait for it to connect and speak. Release to send or slide away to cancel. Releasing during connection cancels the attempt. The next turn can reuse the connection for two minutes.
- **Auto-send** applies to tapped recordings. Turn it on to send after at least half a second of detected speech followed by a 1.5-second pause. The app remembers this choice on the current device. Holding always waits for release.
- **Live** opens a continuous conversation. Tap the microphone to mute or unmute. **End Live** closes the call. Local Nemotron filters the microphone on the device by default.
- **System Push-to-Talk** in iPhone **Settings** connects the system button to the default agent. Turn it off to use the in-app microphone. The Apple Watch Push-to-Talk shortcut opens the voice controls without starting a call.
- **Telegram** messages and voice notes stay in Telegram. In a linked chat the Talk control opens voice with the selected OpenClaw agent.

Direct text uses [OpenClaw WebChat](https://docs.openclaw.ai/web/webchat) over an operator socket. It loads up to 60 recent messages through `chat.history`, submits text with `chat.send` and displays streaming replies. Each named agent uses a stable `agent:<id>:agentondemand-chat` session across devices. In-conversation OpenClaw Talk uses the same session key. The gateway and provider control transcript persistence and how much history is available. Telegram and custom voice servers manage their own histories. Reconnecting reloads history without resending an interrupted message. On Android phones and iPhone, if a send lost its acknowledgement, check the refreshed history before choosing **Restore draft**, **Append to draft** or **Dismiss**. Recovery stays in memory for that gateway and agent. Leaving the conversation or terminating the app clears it. Once the gateway acknowledges a send or starts streaming the reply, the app relies on saved history.

### OpenClaw chat privacy

Direct conversations in this app use saved gateway history. **Saved chat** (the info button on Apple Watch) explains how to start a separate [OpenClaw Incognito thread](https://docs.openclaw.ai/sessions#incognito-sessions). On a secure gateway, **Open Control UI** opens the HTTPS origin in the system browser where available. The app strips the gateway path and query and sends no credentials, chat history or draft. For a custom dashboard path, a local WebSocket address or a watch without a browser, open your usual Control UI separately.

Choose **New thread → Incognito** in the Control UI before typing. An Incognito conversation stays in that interface. Its gateway history expires after 24 hours or a gateway restart, whichever comes first. Providers, tools and diagnostic logs may retain data. Existing conversations, Telegram messages and live voice sessions keep their usual retention.

### Optional Telegram sign-in

Choose **Connect Telegram** during initial setup or open the Telegram connection in **Settings**. Use a phone number, or on Apple devices scan the displayed Telegram QR using an existing Telegram session on another device. On Apple Watch, phone number entry is under **Info**. The [Telegram login QR](https://core.telegram.org/api/qr-login) is separate from the gateway setup QR.

### Telegram privacy on each device

[Secret Chats](https://telegram.org/faq#q-how-are-secret-chats-different) are separate, device-specific, end-to-end encrypted conversations. They do not convert an existing cloud chat or sync to your other devices. Wait for key exchange to finish before sending. The lock marks the Secret Chat.

| Device | Start a Secret Chat | Change a timer | Send a one-time attachment in an eligible ordinary one-to-one chat |
| --- | --- | --- | --- |
| iPhone | Open a contact’s chat and choose the chat settings menu → New Secret Chat | Chat settings menu → Disappearing messages | In the chat settings menu enable **Send next photo or voice note once**. Confirm **Send once** in the photo preview or record a Telegram voice note. |
| Apple Watch | From the chat list choose New → Secret Chat and select a contact | Timer button in the chat | Choose **Send once** in the photo preview or select the circled **1** in the voice recorder. |
| Android phone | Chat settings → New Secret Chat → Start Secret Chat | Chat settings → Disappearing messages | Choose **View once** in the photo preview or **Send once** while recording. |
| Wear OS | Chat settings → New Secret Chat → Start Secret Chat | Chat settings → Disappearing messages | Choose **Send once** while recording a voice note. |

[Telegram cloud auto-delete](https://telegram.org/blog/autodelete-inv2) applies to new messages from the time they are sent. The choices are Off, 1 day, 1 week and 1 month. Secret Chats also offer 5, 10 or 30 seconds, 1 minute and 1 hour after reading. The app displays the confirmed timer and reports rejected changes. Some chats require administrator privileges.

Secret Chats exclude agent commands, automatic replies, live agent routing and autoplay. Secret Chat previews are hidden in chat lists and recognized Telegram notifications. The app skips automation on messages marked as self-destructing or counting down to automatic deletion. [One-time media](https://core.telegram.org/tdlib/docs/classtd_1_1td__api_1_1message_self_destruct_type_immediately.html) uses Telegram’s native send flag. Incoming protected media shows a placeholder because the ordinary photo viewer and player support caching and replay. Use a compatible Telegram client to open one-time cloud media.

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

### Android phone and Wear OS

When the phone app stops in the background, it closes the visible OpenClaw text chat connection. Returning reloads the saved conversation from the gateway without replaying a send. Unsent text stays in the open screen while the process is alive.

On a phone, open a Telegram conversation to type, select **Photo** to preview a picture with your draft as its caption, or use **Record** to make an Opus voice note. Under **Chat settings**, turn on **Autoplay new voice notes** for individual chats or select an OpenClaw agent and **Save voice link**. You can also enter its ID or revert to matching by name. The link routes live voice only. **Mark as agent** separately authorizes Telegram commands.

On Android phones, long-press an ungrouped Telegram chat marked as an agent and choose **Set agent ID** to change the Talk destination. Filtered chats cannot trigger autoplay or agent commands. You can remove an existing label or autoplay setting in chat settings.

On Android phones, search **Chats and agents** by chat title or agent name. Filtered results stay collapsed until you open them. To share text from another app, select AgentOnDemand in Android’s share sheet, choose a Telegram chat and tap **Add to draft**. This appends to any current draft. Review the result before sending. Pending shares are held in memory until you use or dismiss them, sign out or the app process ends.

On Android phones, use **Cancel loading** to cancel a pending voice note or **Stop** during playback. Deleted messages are removed from autoplay. **Quick replies** sends a preset message without replacing your draft. Long-press eligible Telegram text to copy it. Direct and Telegram chats render inline Markdown, confirm web destinations before opening links, and display fenced code with language labels and a Copy code button. Telegram also supports native preformatted blocks and respects copy restrictions. Bot keyboards support callback buttons and web links. The app checks the latest button before using it and asks you to choose again if it changed.

With calendar access enabled, **#calendar** reports the next timed event or the first gap of at least 15 minutes between meetings in the next eight hours. Android distinguishes a missing permission from an empty schedule.

The paired phone gateway can request **device.info** for recent Talk startup timings or **device.status** for timings, battery and Telegram connection state. The status response excludes message bodies, Telegram logs and credentials.

On Wear OS, select an agent to talk or open **Chat**. The watch keeps its own gateway credentials and Telegram session. Its Telegram view supports text, voice notes and incoming photos. Use **Chat settings** to select a voice agent, enable autoplay or authorize commands on the watch.

Android uses a [microphone foreground service](https://developer.android.com/develop/background-work/services/fgs/service-types#microphone) for an active voice session. End the session in the app or from the ongoing notification. The phone widget and **OpenClaw voice** Quick Settings tile open the controls and leave the microphone off until you start talking.

Allow notifications for Telegram message alerts, **Reply** and **Mark read**. These rely on the connected TDLib session. There is no push service to wake a stopped Android process.

## Apple messaging features

Real-time text; voice notes (waveform + OGG Opus); photos with captions (send on iPhone, Android and Apple Watch); inline video/GIF/video-note playback; stickers (WebP + Lottie); reactions; replies; system-share of messages/media/locations; message info; delete for self/everyone; tappable URLs, Apple Music links, phone numbers, and addresses (open in Maps).

- **Voice message autoplay** — In a Telegram chat, tap **••• → Auto-play voice messages**. A speaker beside the chat title shows when autoplay is on. On Apple Watch, **Settings → Walkie-Talkie** lets you pause autoplay for all selected chats. Secret Chats always require manual playback.
- **Walkie-Talkie** — Hold to record a voice note and release to send. On Apple Watch, open Walkie-Talkie and enable **Lift to Speak** to raise your wrist to record and lower it to send.
- **Secret chats** (end-to-end encrypted), **location sharing**, **contacts / new chats**, **chat folders**, pin/mute, read receipts, unread badges, **global + in-chat search**.
- **Siri & Shortcuts**, **watch-face complications**, **notifications** with smart link actions, **double-tap** gesture, account/session management, block/report, background sync, haptics.

---

## The AI agent channel

For the optional Telegram integration, mark a chat as an assistant chat using the brain icon on Apple devices or **Chat settings → Mark as agent** on Android phones or Wear OS. Direct OpenClaw connections work without designating a Telegram chat.

### 1. Telegram `#`-commands

Telegram commands work without a gateway. On Android, **Settings → Telegram → Answer natural questions** recognizes specific read-only questions such as “How many steps today?” in designated chats. This option is off by default and a configured command token takes precedence. Use `#help` to see the commands on your device.

The full Apple command set includes the following.

**Read / status:** `#status` `#json` `#capabilities` `#session` `#health` `#heart` `#steps` `#rings` `#o2` `#sleep` `#workout` `#calendar` `#weather` `#music` `#battery` `#focus` `#noise` `#temp` `#vo2` `#speed` `#distance` `#respiratory` `#reminder` `#altitude`

- `#json` — a parseable JSON status snapshot (instead of prose)
- `#capabilities` — what this device can sense/do right now, plus the command list
- `#session` — the device's stable session id

**App actions from designated assistant chats** use the same per-action modes as the paired OpenClaw gateway. The default is **Allow automatically**. Only mark chats you trust as agents. In a group, the designation applies to the whole chat. Category permissions and any configured Telegram command token still apply.

- iPhone, Android and standalone Apple Watch support `#open <url>`, `#navigate <place>` and `#directions <place>`.
- iPhone and Watch also support `#play <song>` and `#call <name>`. A call requires one matching Telegram contact. To check the name and username or ID before each call, set **Call Telegram contact** to **Ask every time**.
- iPhone and Android support `#remind <text>`. On Android, use `#reminders` to read the next pending item. Telegram cannot request a Shortcut or launch a selected Android app.
- The existing notification commands keep their previous behavior.

**Interrupt:** `#alert <text>` — a critical notification that bypasses silent/Focus · `#notify <text>` — time-sensitive

`#help` lists everything.

### 2. OpenClaw node — the structured tool channel

The phone (and the watch) register as first-class **OpenClaw nodes**, so the agent queries the device directly as JSON — no chat round-trip. Implemented to OpenClaw's real node protocol: a persistent Curve25519/Ed25519 device identity, a v3-signed connect over the gateway WebSocket, and `node.invoke` handling.

The devices connect to OpenClaw as nodes. They do not host an MCP server. The gateway sends a `node.invoke.request` event. The device checks the requested command, rate limit and required consent, then responds with `node.invoke.result`. The `device.info` result includes platform, app and session ID. Android also includes the device model. Basic device info and battery need no category toggle. Location, health and calendar commands check the corresponding permissions.

iPhone and Android node commands include `battery.get` `location.get` `health.snapshot` `device.info` `heart.get` `steps.get` `sleep.get` `workout.get` `calendar.get` `weather.get` `system.notify`. Apple devices also support **watch-only sensors relayed over WatchConnectivity** such as `watch.heart` `watch.temp` `watch.o2` `watch.rings` `watch.health`.

On Android, `#focus` or `#dnd` reports the notification interruption filter. It does not change Do Not Disturb. With Location sharing and precise location permission, `#altitude` or `#alt` reports a cached fix up to five minutes old, including its age and vertical accuracy when available. It identifies the reference as mean sea level or the WGS84 ellipsoid. It never starts GPS or includes coordinates in this reply.

Android reads health data from Health Connect where available. Sleep uses the Health Connect aggregate from the start of yesterday in the phone’s time zone through the current time. This includes naps. **Review health access** includes workouts. `workout.get` reports the category, duration and local date of the most recent exercise session in the past seven days. Workout titles and notes stay private. The full Android `#status` reply includes Do Not Disturb, the first pending local reminder and fresh altitude when available. Android reminders live in **Settings → App actions → Local reminders**. They have no scheduled alarm or calendar sync.

Android location replies, snapshots and forecasts use the newest enabled provider fix from the last five minutes. Telegram’s **Look up city** option is off by default. On Android 13 and later it allows the Android geocoder to receive coordinates rounded to 0.01° and returns only the city and region when available. After 2.5 seconds or if lookup fails, Telegram uses the usual coordinate reply. Gateway location requests keep their numeric response.

Android `weather.get` and `#weather` require Location permission and **Allow weather forecasts**, which starts off. Requests send coordinates rounded to 0.1° to [MET Norway](https://api.met.no/doc/TermsOfService) and expose your network IP to that provider. Forecast summaries use MET Norway data under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

Gateway addresses sync through iCloud as defaults for a new Apple device. A device with a saved route keeps its own addresses and reconnect preference. Direct pairing grants and device identities stay local. Saved gateway credentials are tied to the selected addresses. Review both addresses before saving because changing either clears the credential fields. Disconnect disables automatic reconnection on that device.

#### Request an app action through OpenClaw

Each device advertises its supported commands. Add the ones you want to the gateway’s `gateway.nodes.allowCommands` list and make sure the agent can invoke them. **Actions** must be enabled on the target device. Choose a mode for each action in **Agent settings → App actions** on iPhone or Watch, or **Settings → App actions** on Android. Settings stay on that device.

- **Allow automatically** (default) runs a permitted request as soon as the app receives it. The app skips its confirmation screen. OS permission prompts and background limits still apply.
- **Ask every time** shows the source and requested action. Keep the app open and the watch awake, then choose **Allow once** or **Decline**. Only one prompt can wait at a time. It expires after at most 25 seconds. Leaving the app cancels the prompt, as does disconnecting the requesting gateway.
- **Disabled** blocks the action for both OpenClaw and designated Telegram chats.

If you used the earlier gateway action switches, previously enabled actions retain **Ask every time** and disabled actions stay **Disabled**.

| Command | Example parameters | Devices | Additional requirements |
| --- | --- | --- | --- |
| `url.open` | `{"url":"https://example.org/"}` | All platforms | HTTP or HTTPS only, without embedded credentials |
| `maps.navigate` | `{"destination":"Union Station"}` | All platforms | Location category enabled |
| `reminders.add` | `{"title":"Pack headphones"}` | iPhone and Android | Calendar category enabled, plus Reminders access on iPhone |
| `app.launch` | `{"package":"com.example.app"}` | Android | Choose one allowed app in App actions. Only its launcher opens, without arguments |
| `shortcuts.run` | `{"name":"Desk lamp"}` | iPhone | Save the exact name of one trusted Shortcut under App actions |

To try a request from the [OpenClaw CLI](https://docs.openclaw.ai/cli/nodes), substitute the paired device’s ID and enable directions on that device.

```sh
openclaw nodes invoke --node "<node-id>" --command maps.navigate --params '{"destination":"Union Station"}'
```

Directions use [Apple Maps](https://developer.apple.com/documentation/mapkit/unified-map-urls) or [Google Maps](https://developers.google.com/maps/documentation/urls/get-started). The [Shortcuts handoff](https://support.apple.com/guide/shortcuts/run-a-shortcut-from-a-url-apd624386f42/ios) passes the saved name without input. A successful handoff reports that the app requested the action. Standalone Apple Watch delegates [supported links to watchOS](https://developer.apple.com/documentation/xcode/allowing-apps-and-websites-to-link-to-your-content). [WatchKit](https://developer.apple.com/documentation/watchkit/wkapplication/opensystemurl%28_%3A%29) does not report whether a link opened. iPhone saves reminders in the default Reminders list.

### 3. Live voice

Choose **OpenClaw Talk** (default) or **Custom voice server** in **Settings** on iPhone, Android or Apple Watch. Settings sync through iCloud; changing the service does not erase the custom server configuration.

OpenClaw Talk streams 24 kHz PCM16 audio through the Gateway WebSocket. OpenClaw owns GPT-Live conversation, interruptions, agent delegation, and saved transcripts. The app provides microphone capture, echo cancellation, playback acknowledgements, and live captions. No separate voice server, voice hostname, or OpenAI credential on the device is needed. Standalone calls outside agent conversations keep the existing `agent:<id>:clawwatch-voice` history. The gateway picks the default session when no agent is selected.

The conversation model can follow the Gateway settings, explicitly use **GPT-Live · ChatGPT first** (`gpt-live-1-codex`), or use **GPT-Live · API** (`gpt-live-1`). The ChatGPT route can fall back to paid API authentication when OAuth is unavailable. Gateway defaults prefer an available configured Platform credential over ChatGPT sign-in. Account/model access remains subject to the Gateway's provider configuration.

**Local Nemotron (rc-voice)** uses a self-hosted realtime voice provider, `rc-voice`, registered on the Gateway by an OpenClaw plugin. A local Nemotron VoiceChat engine hears and speaks, and the OpenClaw agent answers. With this provider the Gateway leaves the agent consult to the client. The app runs `openclaw_agent_consult` itself: it starts the run with `talk.client.toolCall`, waits for the run's final chat message (up to 120 seconds) and returns the answer with `talk.session.submitToolResult`. Other provider tool calls are refused. This option also requests `operator.read` to receive chat events, so the Gateway asks you to approve the device again the first time you use it.

**Filter Live microphone** appears when you choose Local Nemotron. On smaller screens the switch reads **Filter Live mic**. Turn it off between calls to compare continuous streaming. Tap-and-send, hold-to-talk, system Push-to-Talk, GPT-Live and custom voice bypass this input filter.

The filter keeps up to 240 ms of recent sound to preserve the start of a word. It streams speech, holds back longer pauses, then signals the end of a turn after 1.28 seconds of quiet. During playback it requires a louder, sustained voice to interrupt. The existing system echo canceller still processes the microphone. The app shows **Listening**, **Thinking** and **Speaking** as the turn progresses.

Update both the rc-voice daemon and its OpenClaw plugin for explicit interruption and completion after playback. The app recognizes support from a playback mark beginning with `rc-live-v1-`. With older servers, interruption still relies on the provider hearing the microphone audio.

For a speaker test, ask a question with a one-second pause in the middle. Check that it produces one answer. Stay silent during the reply and check for an extra user transcript. Next, correct the question during the thinking cue and during a longer answer. The earlier answer should stop and stay stopped. Try a short reply immediately after playback, then repeat with headphones and with filtering off.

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

#### Android builds

Build the phone and [standalone Wear OS](https://developer.android.com/training/wearables/apps/standalone-apps) packages in sequence. They share a Gradle project and application ID. The debug APKs are written to `build/android/` and `build/android-wear/` respectively.

```bash
bash Scripts/build-android.sh
AOD_WEAR=1 bash Scripts/build-android.sh
```

The pinned Swift 6.4.1 Android toolchain uses SwiftPM’s native build engine for compatibility with SkipAndroidBridge. See [Testing gateway setup](#testing-gateway-setup) for emulator checks.

### 4. TestFlight archives

The App Store Connect listing is **AgentOnDemand AI**; the device display name is **AgentOnDemand**. Archive the **ClawWatch iOS** scheme with `EXCLUDED_ARCHS=armv7k`. Before exporting with the `app-store-connect` method, prepare the archive:

```bash
python3 Scripts/prepare-testflight-archive.py /path/to/AgentOnDemand.xcarchive
```

TDLib's packaged Watch framework declares watchOS 4 even when Xcode links its arm64 binary for watchOS 26. The script raises that framework's metadata to its actual binary minimum, checks it against the Watch app's deployment target, and restores the archive signatures. This prevents App Store Connect validation error 90208. Run it after each archive and before `xcodebuild -exportArchive`; it is safe to rerun.

---

## Testing gateway setup

Run `python3 Tests/AgentRegression/run.py` on macOS with Xcode installed. It runs AgentCore tests and the pairing, Watch, transport and voice regression checks.

Install the corresponding [Android debug APK](#android-builds) on each fresh disposable emulator. Replace the sample serials with values from `adb devices`. Leave Health Connect access denied for the phone navigation test. For `--voice`, allow microphone and notification access and keep the emulator awake with silent audio input.

```bash
python3 Scripts/test-android-navigation.py --serial emulator-5554
python3 Scripts/test-android-navigation.py --serial emulator-5554 --gateway --voice --actions
python3 Scripts/test-android-navigation.py --serial emulator-5556 --gateway --voice --wear
```

Pairing tests need Python `websockets` 13 or newer. They leave the emulator paired to a loopback fixture and verify that a cold launch restores history without sending a second message. Clear the test app’s data on that emulator before repeating the pairing test.

- `--voice` checks the microphone service, Live, mute, tap-to-send, repeat holds on the same session and hangup.
- `--actions` checks automatic local reminders, disabled weather sharing, the app selection restriction, individual permission settings, URL validation and prompt handling.
- `--wear` uses the standalone watch setup, agent and chat screens.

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
