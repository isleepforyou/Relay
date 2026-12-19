# Relay for Windows and macOS

[Download Relay.exe](https://github.com/isleepforyou/Relay/releases/latest/download/Relay.exe) · [All releases and checksums](https://github.com/isleepforyou/Relay/releases)

Relay types French and English dictation into the active window. On Windows, Right Ctrl preserves both languages, F9 translates to English and F10 translates to French.

## macOS 13 or later

[Download the Mac app](https://github.com/isleepforyou/Relay/releases/latest/download/Relay-macOS.zip) for Apple silicon. Unzip it, drag Relay.app to Applications and open it. This app has an ad hoc signature and no Apple notarization. If Gatekeeper blocks opening, review [Apple’s instructions](https://support.apple.com/en-us/102445) and verify the archive against SHA256SUMS.txt before deciding whether to trust it.

Enter the ElevenLabs key and optionally a DeepL key, or select sample text mode. Save and allow Accessibility for shortcut detection and typing. Return to settings and save again after granting access. Allow microphone access for live speech. If necessary quit and reopen after changing permissions. Keys are stored in your login Keychain. Use the Relay menu bar item for settings, cancellation, or Copy Last.

- Tap **Right Option** briefly to start, then again to finish.
- For English, hold Shift while tapping Right Option, then release Shift. Repeat to finish.
- For French, use Command instead of Shift.
- Tap within 450 ms and release modifiers before insertion. The menu bar shows the recording mode. Try Notes first. Use Copy Last if an app ignores Unicode typing. Avoid sensitive fields. Focus checks cannot detect every field change.
- Only live mode streams microphone audio to ElevenLabs. Translation also sends text to DeepL. The 10-minute limit applies on both platforms.

To build on a Mac with Xcode command line tools, run `bash mac/build.sh`. It builds for Apple silicon, checks the signature and runs offline tests.

## Windows x64

From a Git checkout, run `.\build.ps1` in Windows PowerShell to run the offline checks and create `outputs\Relay-Windows.zip`. The source is in `src\Relay.cs`.

Run Relay.exe on Windows 10 or 11 with .NET Framework 4.8. This portable build is unsigned. It uses the Windows default microphone and does not install drivers, start at login, or require administrator access.

## Try it without a key

1. Select **Test shortcuts with sample text** and click **Save and hide**.
2. Click inside Notepad. Tap Right Ctrl, wait for the high tone, then tap Right Ctrl again. You should see “Bonjour, ready to play ?” without a newline. F9 and F10 have their own samples.
3. Try the same in an open game chat. If typing is ignored, double-click the teal waveform in the notification area, select Ctrl + V and save. If that also fails, try Copy only and paste manually. The app cannot tell whether a game accepted the input.
4. Turn test mode off when you add your keys. Test mode stays enabled across restarts until you uncheck it.

## Live setup

Create an [ElevenLabs API key](https://elevenlabs.io/app/settings/api-keys) with speech-to-text access. Paste it into Relay, uncheck test mode and click Save and hide. Right Ctrl preserves the spoken languages. Scribe v3 Live uses multilingual mode. No glossary or transcript editing add-ons are enabled.

**Remove fillers, stumbles and false starts** is enabled by default on both platforms, including upgrades. It asks Scribe to clean up the speech before inserting or translating it. It can miss some hesitations or remove intended repetitions. Turn it off and save before recording when exact wording matters.

### Optional translation

1. Sign up for [DeepL API Developer](https://www.deepl.com/en/signup?cta=checkout&is_api=true&productId=api-developer) or use your existing API plan. Relay only sends text to DeepL. Check the [current allowance](https://support.deepl.com/hc/en-us/articles/360021200939-DeepL-API-plans).
2. In [API Keys & Limits](https://app.deepl.com/your-account/keys), choose **Create key**, name it Relay, confirm and copy it.
3. Open Relay settings from the system tray or Mac menu bar. Paste into **DeepL API key** and choose **Save and hide**. Keep your ElevenLabs key in the first field.
4. On Windows, try F9 with a French sentence for English output, then F10 with English for French. Right Ctrl still uses only ElevenLabs. On Mac use the shortcuts above. Translation detects the source language of the whole transcript, so embedded words can remain untranslated.

Tap the same shortcut twice per message. Other Relay hotkeys are ignored while recording. Escape and Enter remain untouched. Release modifiers before insertion. The red tray icon means recording, orange means processing and teal means idle. Recording stops and processes after 10 minutes. To discard, right-click the tray icon and choose Cancel recording. Closing settings hides the window. Quit exits and releases F9 and F10.

## Troubleshooting and privacy

- Use a headset. The simple volume threshold suppresses quiet output, but cannot distinguish your speech from nearby voices. Audio streams to ElevenLabs during recording, including quiet periods. Cancel cannot retract audio already sent. F9 and F10 send transcript text to DeepL.
- Keep the same text field focused until insertion. Relay checks the foreground window and native focus, but cannot distinguish every field inside a browser or game. Avoid password fields. Use Copy only if you need to review before inserting.
- Copy last retrieves the last result from memory, including the original when translation failed. Ctrl + V mode temporarily uses the clipboard and attempts to restore plain text. For rich content it switches to typing. Clipboard history or sync may retain copied text.
- If a shortcut is busy, close the conflicting app and restart Relay. Some games, exclusive fullscreen modes or elevated apps may block hotkeys or input. Try borderless mode. Do not bypass anti-cheat protections.
- Check Windows microphone privacy permissions for desktop apps and the default recording device. For connection errors, check your balance, API permissions, model availability and internet access.
- Keys and preferences are encrypted with Windows CurrentUser DPAPI in %LOCALAPPDATA%\RelayDictation\settings.bin. Other programs running as you may decrypt them. Relay saves no recordings or transcript files. To remove, quit, delete that settings file and remove the portable files. Revoke unused keys at the provider.

## Build from source in PowerShell

To publish a new version, push the tested commit to main, then create and push a new version tag. For example, run `git tag v0.2.1` followed by `git push origin v0.2.1`. GitHub Actions runs the offline checks and builds both desktop apps from that tag. Use a fresh tag for each version.

From the folder containing Relay.cs run

    C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /platform:x64 /target:winexe /r:System.Net.Http.dll /r:System.Web.Extensions.dll /r:System.Security.dll /out:Relay.exe Relay.cs

## Upgrading an existing Windows installation

Settings and the API keys stay in the current Windows user's encrypted settings file, separate from Relay.exe. The app never needs GitHub credentials. The maintainer runs `.\install-release.ps1 -Tag v0.3.0` (substitute the latest stable tag) on this PC after publishing. The script uses local GitHub sign-in, checks the release checksum, replaces the idle executable, keeps the previous version and verifies startup and unchanged settings. For the first upgrade from v0.2.0, quit from the tray first. Later builds can close automatically when idle. Copy Last is in memory only and clears at restart.

Long dictations stream continuously. Relay looks for a pause after 18 seconds and finalizes a section by 30 seconds, then inserts the combined text when you stop. If a stream fails, Copy Last can recover completed sections. Use the same hotkey to stop early. After 10 minutes Relay ends recording automatically.
