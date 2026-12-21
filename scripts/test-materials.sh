#!/bin/zsh
# Run after scripts/test.sh. SwiftPM may emit one combined object or per-file objects.
set -euo pipefail
cd "${0:A:h:h}"
objects=(.build/release/RecorderCore.o(N))
module_path=.build/release
if (( ! ${#objects} )); then
  objects=(.build/release/RecorderCore.build/*.swift.o)
  module_path=.build/release/Modules
fi
swiftc -target "$(uname -m)-apple-macosx15.0" -module-cache-path .build/clang-cache \
  -I "$module_path" "${objects[@]}" \
  Sources/RecorderApp/{EngineInstaller,SettingsStore,TranscriptionModel,MeetingMaterialsModel}.swift \
  Tests/MaterialsIntegration.swift -o .build/MaterialsIntegration
.build/MaterialsIntegration
