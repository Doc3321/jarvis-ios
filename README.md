# Jarvis for iPhone

A private iPhone client for a self-hosted assistant. **Proprietary: all rights reserved (see LICENSE).**
No contributions are accepted, and the app is not distributed outside its owner's TestFlight.

This repository holds no server addresses, credentials or personal data. The server is entered at sign-in
(or provided to the build as an encrypted secret). Builds run on GitHub-hosted macOS runners only for the
owner's own pushes, never for pull requests.

Build: `brew install xcodegen && xcodegen generate`, then open `Jarvis.xcodeproj` (iOS 26, Xcode 26).
