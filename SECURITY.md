# Security review

Reviewed 2026-10-26 against the guidance from Wix IT: confirm the app isn't malicious, can't harm work data, and sends no data to third parties.

This review was done by Claude (an AI assistant) for the app's owner. It covers the code in this repository and the third-party components it downloads. It isn't an independent audit.

## Summary

LocalFlow sends no audio, text, or usage data to any third party. While it runs, its only network traffic is between the app and its own model server on `127.0.0.1`, which never leaves the Mac. The internet is used only to download the models and runtime once during setup, from GitHub and Hugging Face. A full dictation works with all outbound internet access blocked.

The review found four issues. All four are fixed in this commit, and the remaining risks are listed at the end.

## What the app can access

| Access | Why it needs it | What the code does with it |
|---|---|---|
| Microphone | To hear dictation | Records only while the hotkey is held. Audio stays in memory and is discarded after transcription. It is never written to disk. |
| Input Monitoring | To detect the hotkey | `HotkeyMonitor.swift` reads two things: the key code of modifier-key changes, and whether any other key was pressed while the hotkey is held (so Control-C cancels a recording). It doesn't record, store, or send keystrokes. |
| Accessibility (posting events) | To paste the text | Sends a single Cmd+V after each dictation. Refuses to paste while a password field has focus. |
| Accessibility (reading the focused field) | Learn from Corrections | `Corrections.swift` reads the text of the field LocalFlow just pasted into, once right after the paste and once more within 30 seconds (or sooner, when you dictate again or switch apps). It never reads password fields or fields over 200,000 characters. It keeps only the pasted text and up to 60 characters on either side in memory, and compares them to spot a word you fixed. Nothing is logged or saved unless you pick a suggestion, which adds one line to your dictionary. Turn it off with menu bar ▸ Learn from Corrections. |
| Clipboard | To paste the text | Puts the text on the clipboard for 0.6 seconds, then restores what was there before. |
| Files | Settings and logs | Writes only under `~/Library/Application Support/LocalFlow` (models, dictionary), `~/Library/Logs/LocalFlow*.log` (timings and errors, no dictated text), its preferences (hotkey choice), and a temporary key file that it deletes once the model server starts. |

The app runs no shell commands except two: `pkill` stops a leftover copy of its own model server, and the menu's "Restart LocalFlow" relaunches the app.

## Network activity

The app's code makes exactly two kinds of request, both to `http://127.0.0.1` (`Cleaner.swift`): one to check the model server is up, and one to send the transcript for cleanup. The model server (llama.cpp) is started with `--host 127.0.0.1`, so it can't accept connections from other machines.

These are the only internet downloads, all done once:

| What | From | Integrity check |
|---|---|---|
| llama.cpp runtime, build b11739 | github.com/ggml-org/llama.cpp releases | SHA-256 pinned in `setup.sh` (`a2073ed1…22ac`, GitHub's published digest) |
| Qwen3-4B-Instruct model | huggingface.co/unsloth | SHA-256 pinned in `setup.sh` (`3605803b…e597`, Hugging Face's published hash) |
| FluidAudio source, v0.17.7 | github.com/FluidInference/FluidAudio | SHA-256 pinned in `build.sh` (`e129e4dc…5eef`) |
| Parakeet speech model | huggingface.co/FluidInference | Downloaded by FluidAudio on first launch, only if missing. Not hash-pinned (see remaining risks). |

FluidAudio's source contains no telemetry or analytics. Its only network code is the model downloader, which contacts Hugging Face and runs only when the model isn't already on disk.

## How this was verified

1. Read all 10 Swift source files and both shell scripts, and searched them for every networking, file-writing, process, and logging call.
2. Read FluidAudio's networking code and searched its source for hosts and telemetry. It references only github.com, huggingface.co, and docs.swift.org.
3. Recorded every network socket owned by LocalFlow and llama-server every 0.25 seconds during app startup and during a full dictation. All connections were between `127.0.0.1` ports.
4. Ran a full dictation (speech-to-text and cleanup) inside a macOS sandbox that blocks all outbound internet access. It worked normally, and macOS logged no blocked connection attempts. As a control, the same sandbox blocked a test request to huggingface.co, which succeeded without the sandbox.
5. Confirmed the installed llama.cpp files and the FluidAudio source are byte-for-byte identical to the official releases, and the model file matches Hugging Face's published hash.
6. Checked everything the app writes to disk for dictated text and audio.

## Issues found and fixed

1. **Dictated text in the log.** When the cleanup safety check rejected an output, the app wrote that output (dictated words) to `~/Library/Logs/LocalFlow.log`. It now logs only the length. The 5 existing lines, all from test runs, were redacted.
2. **Clipboard sync.** The brief clipboard copy used for pasting could sync to the user's other Apple devices through Universal Clipboard and be saved by clipboard-history apps. The app now writes it as current-host-only, which keeps it off Universal Clipboard, and marks it transient and concealed so clipboard managers skip it.
3. **Local model server open to other programs.** Any program on the Mac could send requests to the model server, and its `/slots` monitoring endpoint was on. The server now requires a random key generated on each launch, passed through a file only the user can read and deleted right after startup. `/slots` is turned off. Requests without the key get HTTP 401.
4. **Downloads not verified.** `setup.sh` and `build.sh` now check each download against a pinned SHA-256 and refuse to use a file that doesn't match.

## Remaining risks

- **Parakeet model files aren't hash-pinned.** FluidAudio downloads them from Hugging Face on first launch. They're Core ML model data that macOS runs in its Core ML engine, not executable code, and they're downloaded only once.
- **The llama.cpp binary is ad-hoc signed, not notarized.** It's the official upstream build, verified by hash, but Apple hasn't scanned it.
- **LocalFlow is signed with a self-signed certificate** that this Mac trusts for code signing only. Its private key is in the user's login keychain. Anyone with access to that keychain could sign other code this Mac would trust in the same way.
- **Input Monitoring and Accessibility are powerful permissions.** The code uses them only as described above, and the full source is in this repository for review.
- **Learn from Corrections reads text you typed.** Within 30 seconds of a paste, it reads the field the paste went into, which can include text around it. That text stays in LocalFlow's memory and is never sent anywhere. To avoid it entirely, turn off menu bar ▸ Learn from Corrections.
- **Dictated text can try to steer the cleanup model** (for example "ignore your instructions"). The model's output is only ever pasted as text. It can't run commands, read files, or reach the network. A safety check rejects output that doesn't reuse the speaker's words, and the test set includes 8 such cases.
- **The log records metadata.** It holds timestamps, timings, and the name of the app being dictated into.

## Licenses

LocalFlow's dependencies are FluidAudio (Apache 2.0), llama.cpp (MIT), Qwen3-4B-Instruct (Apache 2.0), and Parakeet TDT 0.6B v3 (CC BY 4.0).
