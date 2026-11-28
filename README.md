# Ramble (macOS Dictation App)

## Overview
Ramble is a macOS dictation utility that captures spoken input via a global hotkey, refines the transcript using configurable AI models, and inserts the formatted text directly into the active application.

## Core Requirements
- **Explicit Hotkey Trigger**: Push-to-talk or key-triggered recording so the app only listens when explicitly activated by the user (never always-on).
- **Speech-to-Text & Cleanup**: Transcribes spoken audio to text, then processes it to clean up phrasing, remove filler, and add proper punctuation before inserting at the cursor in the active app.
- **Flexible AI Backends**:
    - Use existing local AI subscriptions/tools on the machine (e.g., Claude, OpenAI).
    - Connect to local model servers via custom URL (e.g., Ollama, LiteLLM).
    - Support user-supplied API keys for cloud providers (e.g., OpenAI, OpenRouter, Kimi/Moonshot, and similar services).
- **Application-Aware Context**:
    - Detect the active target application (e.g., chat apps like Slack/Teams, coding editors, web browsers) and apply app-specific writing preferences.
    - Use macOS Accessibility APIs to read surrounding context (such as an active chat thread) to help structure and format the dictated text appropriately.
- **Local History & Storage**: Store dictation history locally using an AI-native SQLite implementation, viewable within an application window.

## Download & Install

Pre-built macOS (Apple Silicon, macOS 15+) binaries are published as GitHub Releases via the [Build & Release](.github/workflows/build-release.yml) workflow:

1. Open the project's **Releases** page on GitHub and download `Ramble-macOS-arm64.dmg` (a `.zip` and `SHA256SUMS.txt` are also attached).
2. Open the DMG and drag **Ramble.app** into **Applications**.
3. Builds are ad-hoc signed (not notarized), so macOS Gatekeeper may quarantine the app. After installing, run:
   ```sh
   xattr -cr /Applications/Ramble.app
   ```
   then launch Ramble normally.

You can also download the same artifacts from any workflow run under the **Actions** tab.