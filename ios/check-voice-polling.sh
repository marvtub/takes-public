#!/bin/bash
# Check Clean Voice polling without building the phone app.
set -euo pipefail
cd "$(dirname "$0")"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
swiftc TakesPhone/VoicePolling.swift tests/VoicePollingTests.swift -o "$TMP/check-voice-polling"
"$TMP/check-voice-polling"
