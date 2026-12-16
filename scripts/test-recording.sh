#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -module-cache-path .build/test-cache -o .build/test-recording Tests/recording-test.swift Sources/Recorte/Recording.swift Sources/Recorte/RecordingDevices.swift Sources/Recorte/AudioMixer.swift
.build/test-recording
