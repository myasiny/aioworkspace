# YasinJr

YasinJr is a native macOS menu bar app for transcribing calls and organizing notes, files, and Codex chats by project. It requires an Apple silicon Mac running macOS 26 or later.

## Get started

1. Install the ChatGPT desktop app and sign in to an account with Codex access. Open Codex once to finish setup. If you use a separately installed Codex executable, set its path in YasinJr’s App settings.
2. Move YasinJr.app to Applications and open it. A local development build may require [approval in Privacy & Security](https://support.apple.com/en-us/102445) on first launch.
3. Click the lightning icon, open the workspace, and choose an existing Codex project or create one from a folder.
4. Add a note or import a file to try processing. To transcribe a call, grant Screen & System Audio Recording permission when macOS asks. Reopen YasinJr after changing that permission.

A personal Codex account can organize sources, create reports, and read its local Codex project history. AI processing uses the account and model configured in Codex. Company search is off on new installs. Turn it on in App settings to use optional services that are available to your Codex session. Private GitHub repositories have their own authentication.

## Capture and project knowledge

- Start and stop transcription from the menu bar or workspace. Apple speech recognition runs on the Mac, and YasinJr keeps captured audio in memory. The microphone starts off. Enable it in the floating controls when you want to include your voice.
- YasinJr sends transcript text and other selected evidence to Codex when generating notes. Notes include highlights, decisions, and actions supported by the source. A temporary source clears after its notes have saved. Codex keeps the resulting chat.
- Import documents, images, code, audio, video, or folders. Files without readable content remain available as attachments. Moving unchanged originals to Trash is a project option.
- Completed Codex chats can join project knowledge after a quiet period. Archive a project in YasinJr to hide it and pause its background work.
- Project Briefing opens with a short stand-up brief covering the current state, work underway, next action, and open dependencies. Source links and a copy button make it easy to share or check. The status report and handoff below it contain more detail.

## Settings and storage

Set a default Codex model, reasoning effort, GitHub credential, and repository update schedule in App settings. Projects can override these settings. Each Git checkout has its own branch, defaults to dev, and updates without overwriting local edits. GitHub credentials use macOS Keychain.

App settings live in ~/Library/Application Support/YasinJr. Local project settings, notes, and checkouts live under .yasinjr in the project folder. The current folder holds curated status and generated briefings. The history folder holds dated source notes. A fresh installation starts with its own settings and reads the projects available to the installed Codex client.

## Build and test

Install Apple’s command-line developer tools, then run:

    ./scripts/build.sh
    ./scripts/test.sh
    ./scripts/test.sh --keychain --audio

The build produces outputs/YasinJr.app. Keep work/signing on your development Mac so builds retain the same macOS permission identity. The build uses a local development signature. Distribution through Gatekeeper without a first-launch exception requires Apple Developer ID signing and notarization.

Tests use generated sources, temporary Git repositories, and a mock Codex server. The optional Keychain and speech checks use isolated credentials and generated silence.
