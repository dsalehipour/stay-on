#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/StayOnTest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let old = root.appendingPathComponent("Codex Lid Awake",isDirectory:true)
let new = root.appendingPathComponent("Stay On",isDirectory:true)
let fm = FileManager.default
let fresh = root.appendingPathComponent("fresh/Stay On",isDirectory:true)
try StayOnStorage.prepare(fresh)
let files = try fm.contentsOfDirectory(atPath:fresh.path)
precondition(files.isEmpty)
try fm.createDirectory(at:old.appendingPathComponent("Exports"), withIntermediateDirectories:true)
for file in ["settings.plist","Exports/previous.zip","activity.log","armed","supervisor.lock","old.command"] {
    try Data(file.utf8).write(to:old.appendingPathComponent(file))
}
try StayOnStorage.prepare(new)
for file in ["settings.plist","Exports/previous.zip","activity.log"] {
    precondition(fm.contentsEqual(atPath:old.appendingPathComponent(file).path, andPath:new.appendingPathComponent(file).path))
}
for file in ["armed","supervisor.lock","old.command"] {
    precondition(!fm.fileExists(atPath:new.appendingPathComponent(file).path))
}
try Data("updated".utf8).write(to:new.appendingPathComponent("settings.plist"))
try StayOnStorage.prepare(new)
let check = try Data(contentsOf:new.appendingPathComponent("settings.plist"))
precondition(check == Data("updated".utf8))
print("Fresh install, settings, logs, exports, exclusions and repeat launch passed")
SWIFT
xcrun swiftc Source/StayOnStorage.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test" "$tmp"
