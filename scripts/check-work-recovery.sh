#!/bin/bash
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

set -euo pipefail
cd "$(dirname "$0")/.."
frameworks=$(cd "${1:?Supply the Debug products directory}" && pwd -P)
stage=$(mktemp -d "${TMPDIR:-/tmp}/folio-restart.XXXXXX")
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    -framework FolioKit -framework WriteKit -framework UndoKit \
    scripts/interface-checks/WorkRecoveryRestart.swift -o "$stage/restart"
LLVM_PROFILE_FILE="$stage/%p.profraw" DYLD_FRAMEWORK_PATH="$frameworks" "$stage/restart" "$stage" all
