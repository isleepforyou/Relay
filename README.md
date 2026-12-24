# Relay for Windows and macOS

[Download Relay.exe](https://github.com/isleepforyou/Relay/releases/latest/download/Relay.exe) · [All releases and checksums](https://github.com/isleepforyou/Relay/releases)

Relay types French and English dictation into the active window. Tap Right Ctrl on Windows or Right Option on Mac to start and stop. You can switch languages mid-sentence.

If Relay hears too little speech or receives an empty transcript, it returns to idle without inserting text or showing an alert. **Copy Last** keeps the previous transcript.

Recording ends by itself after two minutes without detectable speech and inserts what you said before then. If the computer goes to sleep, dictation stops and the microphone closes. Completed sections stay in Copy Last.

## macOS 13 or later

[Download the Mac app](https://github.com/isleepforyou/Relay/releases/latest/download/Relay-macOS.zip) for Apple silicon. Unzip it, drag Relay.app to Applications and open it. This app has an ad hoc signature and no Apple notarization. If Gatekeeper blocks opening, review [Apple’s instructions](https://support.apple.com/en-us/102445) and verify the archive against SHA256SUMS.txt before deciding whether to trust it.

Copy your ElevenLabs key and click **Paste** or press **Command + V** in the secure field. The key is stored in your Mac login Keychain when you save. Your Windows settings are separate. Sample text mode works without a key.

Leave **Open in background at login** checked and click **Save and hide**. Allow Accessibility for shortcut detection and typing, then save again. Allow microphone access for live speech. If macOS requests approval, check System Settings → General → Login Items. After setup Relay starts in the menu bar with the shortcut ready. Open Settings from the Relay menu to change the login option. The microphone stays off until you start dictation.

- Tap **Right Option** briefly to start, then again to finish.
- Tap within 450 ms and release modifiers before insertion. The menu bar waveform turns red while recording and orange while processing. Try Notes first. Use Copy Last if an app ignores Unicode typing. Avoid sensitive fields. Focus checks cannot detect every field change.
- Only live mode streams microphone audio to ElevenLabs. The 10-minute limit applies on both platforms.

To build on a Mac with Xcode command line tools, run `bash mac/build.sh`. It builds for Apple silicon, checks the signature and runs offline tests.

### Mac updates

Install version 0.8.0 or newer once in /Applications or ~/Applications. Relay checks the public GitHub releases at startup and daily with a battery-friendly scheduling tolerance. No GitHub account or token is required. Use **Check for Updates…** for an immediate check or uncheck **Automatic Updates** in the Relay menu to opt out.

The app downloads newer stable versions only, verifies the detached signature before extraction and waits for dictation and settings to close. It swaps the app in place and relaunches it. If launching fails, Relay attempts to restore the old app. Settings and keys remain outside the bundle. Copy Last clears on restart. macOS can ask to approve app management, Accessibility, Keychain or microphone access again, especially with ad hoc signatures. Install in your own Applications folder if you cannot write to the system folder.

If an update fails, the menu offers a retry. The [release page](https://github.com/isleepforyou/Relay/releases) remains available for manual installation. See [release signing](SIGNING.md) for the differences between Relay verification, notarization and Authenticode.

### Battery and background use

When idle, the Mac app listens for modifier changes. It checks input counters only on Right Option events to distinguish a tap from a shortcut. It runs no polling loop, opens no microphone and maintains no transcription connection between dictations. Recording uses a reusable conversion buffer and requests audio in 100 ms blocks to limit CPU and network wakeups. Relay asks macOS not to nap it only while you dictate. If you connect or remove a headset, recording continues with the new default microphone. Relay cancels its recording deadline and response timer when their work ends.

The Mac build checks audio frame encoding against the previous encoder using 6,000 synthetic frames. In CI, it also runs a short idle CPU measurement without reading a key or starting a recording. These are diagnostic measurements, not estimates of battery life.

## Windows x64

From a Git checkout, run `.\build.ps1` in Windows PowerShell to run the offline checks and create `outputs\Relay-Windows.zip`. The source is in `src\Relay.cs`.

Run Relay.exe on Windows 10 or 11 with .NET Framework 4.8. This portable build is unsigned. It uses the Windows default microphone and does not install drivers or require administrator access.

To start in the notification area at sign-in, add a per-user Startup shortcut to the installed Relay.exe with the argument `--tray`. The shortcut uses the existing saved key. Remove that shortcut to stop automatic launch. The portable executable alone does not create a startup entry.

## Try it without a key

1. Select **Test shortcuts with sample text** and click **Save and hide**.
2. Click inside Notepad. Tap Right Ctrl, wait for the high tone, then tap Right Ctrl again. You should see “Bonjour, ready to play ?” without a newline.
3. Try the same in an open game chat. If typing is ignored, double-click the teal waveform in the notification area, select Ctrl + V and save. If that also fails, try Copy only and paste manually. The app cannot tell whether a game accepted the input.
4. Turn test mode off when you add your key. Test mode stays enabled across restarts until you uncheck it.

## Live setup

Create an [ElevenLabs API key](https://elevenlabs.io/app/settings/api-keys) with speech-to-text access. Paste it into Relay, uncheck test mode and click Save and hide. Right Ctrl preserves the spoken languages. Scribe v3 Live uses multilingual mode. No glossary or transcript editing add-ons are enabled.

**Remove fillers, stumbles and false starts** is enabled by default on both platforms, including upgrades. It asks Scribe to clean up the speech before inserting it. It can miss some hesitations or remove intended repetitions. Turn it off and save before recording when exact wording matters.

Tap the same shortcut twice per message. Escape and Enter remain untouched. Release modifiers before insertion. The red tray icon means recording, orange means processing and teal means idle. Recording stops and processes after 10 minutes. To discard, right-click the tray icon and choose Cancel recording. Closing settings hides the window. Quit closes Relay.

## Troubleshooting and privacy

- Use a headset. The simple volume threshold suppresses quiet output, but cannot distinguish your speech from nearby voices. Audio streams to ElevenLabs during recording, including quiet periods. Cancel cannot retract audio already sent.
- Keep the same text field focused until insertion. Relay checks the foreground window and native focus, but cannot distinguish every field inside a browser or game. Avoid password fields. Use Copy only if you need to review before inserting.
- Copy last retrieves the last result from memory. Ctrl + V mode temporarily uses the clipboard and attempts to restore plain text. For rich content it switches to typing. Clipboard history or sync may retain copied text.
- If a shortcut is busy, close the conflicting app and restart Relay. Some games, exclusive fullscreen modes or elevated apps may block hotkeys or input. Try borderless mode. Do not bypass anti-cheat protections.
- Check Windows microphone privacy permissions for desktop apps and the default recording device. For connection errors, check your balance, API permissions, model availability and internet access.
- Keys and preferences are encrypted with Windows CurrentUser DPAPI in %LOCALAPPDATA%\RelayDictation\settings.bin. Other programs running as you may decrypt them. Relay saves no recordings or transcript files. To remove, quit, delete that settings file and remove the portable files. Revoke unused keys at the provider.

## Build from source in PowerShell

To publish a new version, push the tested commit to main, then create and push a new version tag. For example, run `git tag v0.8.1` followed by `git push origin v0.8.1`. GitHub Actions runs the offline checks and builds both desktop apps from that tag. Use a fresh tag for each version.

From the folder containing Relay.cs run

    C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /platform:x64 /target:winexe /r:System.Net.Http.dll /r:System.Web.Extensions.dll /r:System.Security.dll /out:Relay.exe Relay.cs

## Upgrading an existing Windows installation

Settings and the API key stay in the current Windows user's encrypted settings file, separate from Relay.exe. The app never needs GitHub credentials. The maintainer runs `.\install-release.ps1 -Tag v0.8.0` (substitute the latest stable tag) on this PC after publishing. The PowerShell 7 script checks the release signature and checksum, replaces the idle executable, keeps the previous version and verifies startup and unchanged settings. For the first upgrade from v0.2.0, quit from the tray first. Later builds can close automatically when idle. Copy Last is in memory only and clears at restart.

Long dictations stream continuously. Relay looks for a pause after 18 seconds and finalizes a section by 30 seconds, then inserts the combined text when you stop. If a stream fails, Copy Last can recover completed sections. Use the same hotkey to stop early. After 10 minutes Relay ends recording automatically.
