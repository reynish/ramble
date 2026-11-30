# Ramble

macOS dictation utility that captures speech via an explicit hotkey, cleans up quick replies or consolidates long rambles into structured text using your choice of AI model, and pastes directly into the active app.

## Features
- **Explicit Hotkey Trigger**: Push-to-talk or toggle recording—only listens while triggered (never always-on), with seamless segment rollover for multi-minute sessions.
- **Cleanup & Ramble Consolidation**: Strips fillers and resolves self-corrections on short dictations, and organizes long stream-of-consciousness rambles into structured sections—folding in late additions and completing cut-off endings without AI chatter.
- **App-Aware Context & Formatting**: Reads active window and thread context via macOS Accessibility for proper nouns and tone, matching output format to the target app (Markdown, Slack `mrkdwn`, plain-text Mail, or literal Terminal/code).
- **Flexible AI Backends**: Use local CLI subscriptions (Claude, OpenAI), local servers (Ollama, LiteLLM), or cloud APIs (OpenAI, Anthropic, OpenRouter, Kimi/Moonshot).
- **History, Vector Search & Tuning**: Local libSQL vector store (`F32_BLOB(512)`) with semantic search, custom rubrics, few-shot feedback memory, and a built-in **Sample Cleanup & Ramble Simulator**.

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
