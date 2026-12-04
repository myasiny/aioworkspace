# YasinJr

Native SwiftUI menu bar app for Apple silicon and macOS 26+. Build with ./scripts/build.sh. Test with ./scripts/test.sh. Use --preview for isolated visual checks.

- Keep captured audio in memory. Include the microphone only after explicit user input.
- Pin jobs to their project. Save and validate notes before removing staged sources. Preserve originals that changed after import and keep dated history separate from current status.
- Store credentials in Keychain. Keep secrets out of project files, command arguments, environment variables, and prompts. Preserve local Git changes. Keep failed jobs recoverable.
- Keep work/signing local and persistent. Preserve the designated signing requirement across updates. Tests must use fixtures and avoid real calls, Codex chats, and credentials.
