# Talk handoff, 2026-12-19

The full notes (server, gateway and deployment state) are in the private
voice server repository, rc-voice-poc, at docs/talk-handoff-2026-12-19.md.

App-side state:

- 7bcc670 turns on echo cancellation before any Talk audio plays and plays
  the connecting chime through the engine's own player. It has not been
  verified on a device yet. Build stamp: 2026-12-19.9 live-echo-cancel.
- Talk connect timings (device.info and device.status, key "talk") record
  each start step, whether echo cancellation came on, and the output route.
- Tests/AgentRegression/run.py probably needs a stand-in for spokenWords
  (added in 23415ef) before the Talk harness compiles.
- Live mode can still hear the agent's own voice in some sessions; check
  the connect timings of an affected session first.
