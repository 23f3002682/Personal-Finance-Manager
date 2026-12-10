#!/usr/bin/env bash
# Portable verification: get deps, regenerate code, check formatting, analyze, test.
# Usage: tools/check.sh [--no-codegen] [--no-test]
# Requires `flutter` on PATH (Flutter 3.47.5 / Dart 3.13.4, see docs/TECH_STACK.md).
set -euo pipefail
cd "$(dirname "$0")/.."

CODEGEN=1
TEST=1
for arg in "$@"; do
  case "$arg" in
    --no-codegen) CODEGEN=0 ;;
    --no-test) TEST=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

flutter pub get
if [ "$CODEGEN" = "1" ]; then
  dart run build_runner build --delete-conflicting-outputs
fi
dart format --output=none --set-exit-if-changed lib test tool integration_test
flutter analyze
if [ "$TEST" = "1" ]; then
  flutter test
fi
echo "CHECK OK"
