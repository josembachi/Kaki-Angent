# Kali Agent

Kali Agent is an Android automation assistant built with Flutter. It combines an AI provider, Android Accessibility Services, voice input/output, and optional remote execution bridges for Termux and Kali Linux.

> **Security notice:** never commit API keys, Telegram bot tokens, remote-server tokens, or personal endpoints. Any credential previously committed to this repository must be revoked and replaced at its provider. Removing a secret from the latest file does not erase it from Git history.

## Main capabilities

- Natural-language interaction through a configurable OpenAI-compatible API.
- Multi-step task execution with an iterative AI/action/result loop.
- Android screen inspection and interaction through an Accessibility Service.
- Voice input and text-to-speech.
- Optional Termux and remote Kali Linux command bridges.
- Task history and memory services.
- Optional Telegram remote control, configured with the user's own bot token.

## Architecture

- **AI service:** communicates with the selected model provider.
- **Task executor and supervisor:** coordinate multi-step actions and evaluate results.
- **Android services:** provide screen interaction and device actions.
- **Termux/Kali bridges:** communicate with separately installed command servers.
- **Memory and history:** preserve selected context and task records.

## Build

Requirements:
- Flutter SDK compatible with the Dart constraint in `pubspec.yaml`.
- Android SDK and Android build tools.

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

The Android package identifier currently remains an internal legacy identifier. It is intentionally not renamed in this cleanup because changing an installed Android application's application ID can break upgrades and requires a coordinated migration.

## AI provider setup

1. Install the application.
2. Open Settings.
3. Choose an OpenAI-compatible provider and its base URL.
4. Enter your own API key.
5. Select a model supported by that provider.

No provider API key is bundled in the source code.

## Android Accessibility

Enable the Kali Agent screen-control service in Android Accessibility Settings when screen interaction is required. Android may require the user to allow restricted settings for applications installed outside an app store.

## Remote execution security

Remote command execution is powerful and must be protected:
- Use a newly generated, high-entropy authentication token.
- Do not expose the server directly to the public internet without TLS and additional access controls.
- Restrict network access and command execution to trusted devices.
- Keep server and app tokens out of source control and logs.
- Review every command policy before enabling remote execution.

The remote server implementation and its token-loading mechanism must be verified separately before this bridge can be considered production-ready.

## Releases

Builds and release artifacts should be published from this repository's own GitHub Actions workflow. Do not download binaries from an unrelated repository.

## Current development status

This repository is under active development. The documented capabilities describe the intended and partially implemented system; they are not a guarantee that every feature is complete or tested on every Android device.
