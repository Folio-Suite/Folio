#!/bin/bash
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

set -euo pipefail
cd "$(dirname "$0")/.."
build_actions=(build)
build_settings=(CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=NO)
if [[ $# -gt 0 ]]; then
    if [[ $# -ne 1 || "$1" != --analyze ]]; then
        echo 'Usage: scripts/check-build.sh [--analyze]' >&2
        exit 2
    fi
    build_actions=(analyze build)
    # Analyzer diagnostics require their own error flag; compiler -Werror is insufficient.
    build_settings+=('CLANG_ANALYZER_OTHER_FLAGS=$(inherited) -analyzer-werror')
fi
# Fail before an expensive build if an Xcode scheme edit drops a Suite app.
ruby - <<'RUBYSCHEME'
require 'rexml/document'
scheme = REXML::Document.new(File.read('Folio.xcworkspace/xcshareddata/xcschemes/Folio.xcscheme'))
built = REXML::XPath.match(scheme, './Scheme/BuildAction/BuildActionEntries/BuildActionEntry')
                   .select { |entry| entry.attributes['buildForRunning'] == 'YES' }
                   .map { |entry| entry.elements['BuildableReference'].attributes['BlueprintName'] }
missing = %w[Write Research Composer FolioKit TypographyKit] - built
abort 'Folio scheme is missing build entries: ' + missing.sort.join(', ') unless missing.empty?
RUBYSCHEME
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/folio-build.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT
xcodebuild -workspace "$PWD/Folio.xcworkspace" -scheme Folio -configuration Debug \
    -skipPackagePluginValidation -destination 'platform=macOS' -derivedDataPath "$build_dir" \
    "${build_settings[@]}" "${build_actions[@]}"
products="$build_dir/Build/Products/Debug"
for app in Write Research Composer; do
    test -x "$products/$app.app/Contents/MacOS/$app"
    embedded=$(find "$products/$app.app" \( -name '*.framework' -o -name '*.dylib' \) -print -quit)
    if [[ -n "$embedded" ]]; then
        echo "Unexpected embedded Suite runtime: $embedded" >&2
        exit 1
    fi
done
for kit in FolioKit WriteKit ResearchKit ComposerKit UndoKit TypographyKit; do
    test -f "$products/${kit}.framework/Versions/A/${kit}"
done
for app in Write Research Composer; do
    test -x "$products/$app.app/Contents/XPCServices/${app}XPCService.xpc/Contents/MacOS/${app}XPCService"
done
test -f "$products/WriteKit.framework/Resources/Base.lproj/Editor.storyboardc/HistoryBrowser.nib"
ruby -r ./scripts/undokit - "$products" <<'RUBYSYMBOLS'
symbols = File.join(ARGV.first, 'UndoKit.framework.dSYM/Contents/Resources/DWARF/UndoKit')
ids = UndoKit.run('dwarfdump', '--uuid', symbols).scan(/^UUID: ([A-F0-9-]+)/).flatten
abort 'Missing or mismatched UndoKit debug symbols' unless ids.sort == UndoKit::UUIDS.sort
RUBYSYMBOLS
bash TypographyKit/Tests/run.sh "$products"
ruby scripts/check-kit-interfaces.rb "$products"
ruby scripts/release.rb verify --products "$products"
bash scripts/build-standalone.sh Folio --derived-data "$build_dir/standalone" --unsigned
echo 'Suite and standalone builds, resources, and framework interfaces passed.'
