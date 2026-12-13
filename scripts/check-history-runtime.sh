#!/bin/bash
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 1 ]]; then
    echo "Usage: scripts/check-history-runtime.sh FRAMEWORK_DIRECTORY" >&2
    exit 2
fi
frameworks=$(cd "$1" && pwd -P)
stage=$(mktemp -d "${TMPDIR:-/tmp}/folio-history.XXXXXX")
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    -framework FolioKit -framework WriteKit -framework UndoKit \
    scripts/interface-checks/WorkHistoryRuntime.swift -o "$stage/consumer"
"$stage/consumer" "$frameworks"
