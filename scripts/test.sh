#!/bin/zsh
set -euo pipefail
PROJECT_DIR="${0:A:h:h}"
WORK="$PROJECT_DIR/work"
mkdir -p "$WORK/swift-cache" "$WORK/test-data"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library \
  -module-cache-path "$WORK/swift-cache" \
  "$PROJECT_DIR/Sources/AudioTiming.swift" "$PROJECT_DIR/Sources/Capture.swift" "$PROJECT_DIR/Sources/Projects.swift" "$PROJECT_DIR/Sources/Models.swift" "$PROJECT_DIR/Sources/Process.swift" \
  "$PROJECT_DIR/Sources/Library.swift" "$PROJECT_DIR/Sources/Activity.swift" "$PROJECT_DIR/Sources/Extraction.swift" "$PROJECT_DIR/Sources/LiveCallSuggestions.swift" \
  "$PROJECT_DIR/Sources/AIInsights.swift" "$PROJECT_DIR/Sources/ProjectStatus.swift" "$PROJECT_DIR/Sources/ProjectActions.swift" "$PROJECT_DIR/Sources/Setup.swift" "$PROJECT_DIR/Sources/ChatMemory.swift" "$PROJECT_DIR/Sources/Codex.swift" "$PROJECT_DIR/Sources/Repositories.swift" \
  "$PROJECT_DIR/Sources/ProjectHandoff.swift" "$PROJECT_DIR/Sources/ProjectConversation.swift" \
  "$PROJECT_DIR"/Tests/*.swift -o "$WORK/yasinjr-tests"
"$WORK/yasinjr-tests" "$WORK/test-data" "$@"
