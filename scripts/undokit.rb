# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'digest'
require 'fileutils'
require 'open3'
require 'tmpdir'

# SwiftPM verifies the archive. Check the publisher and sealed contents of
# the resolved artifact before making its Mac slice visible to any linker.
module UndoKit
  TEAM = 'FT9KDL728H'.freeze
  CERTIFICATE = 'b2cb2851074eb70fbdf5f64410606c83341d088f7874934f565f429eb0cef6b8'.freeze
  CDHASH = '0cfdd898209062d42fad408da33dd4319883fa0017126ddd6a7f4b2e5a354f68'.freeze
  SHA256 = '2cab934cb8a280391064415abaa5a4d1b9697a5b37501182024a0c4c00b12e7c'.freeze
  URL = 'https://github.com/Folio-Suite/UndoKit/releases/download/1.0.0/UndoKit-1.0.0-build5.xcframework.zip'.freeze
  UUIDS = %w[621592FA-49C5-3ED8-AC78-714072FBC39F C805E514-1B7C-3E4D-ACCA-C939DAB3DEA0].freeze
  module_function

  def identity
    { 'revision' => 'e77cb0969bf62cac0e577af2b0f3a1b15a92c132', 'tag' => '1.0.0',
      'version' => '1.0.0', 'build' => '5', 'url' => URL, 'sha256' => SHA256,
      'team' => TEAM, 'certificate' => CERTIFICATE, 'cdhash' => CDHASH, 'uuids' => UUIDS }
  end

  def pin(manifest)
    source = File.read(manifest)
    unless source.scan(/url:\s*"([^"]+)"/).flatten == [URL] &&
           source.scan(/checksum:\s*"([^"]+)"/).flatten == [SHA256]
      raise 'Unexpected UndoKit binary pin'
    end
    identity
  end

  def run(*args)
    text, status = Open3.capture2e(*args)
    raise text unless status.success?
    text
  end

  def verify(path, directory)
    run('/usr/bin/codesign', '--verify', '--strict', path)
    prefix = File.join(directory, 'publisher')
    info = run('/usr/bin/codesign', '-d', '--verbose=4', "--extract-certificates=#{prefix}", path)
    unless info.lines.any? { |line| line.start_with?('Authority=Apple Distribution:') } &&
           info.include?("TeamIdentifier=#{TEAM}\n") && info.match?(/^Timestamp=.+$/) &&
           info.include?("CandidateCDHashFull sha256=#{CDHASH}\n") && Digest::SHA256.file("#{prefix}0").hexdigest == CERTIFICATE
      raise 'Unapproved UndoKit publisher or build'
    end
  end

  def stage
    pin(ENV.fetch('SCRIPT_INPUT_FILE_1'))
    source = ENV.fetch('SCRIPT_INPUT_FILE_0')
    Dir.mktmpdir('UndoKit-', ENV.fetch('TARGET_TEMP_DIR')) do |tmp|
      copy = File.join(tmp, 'UndoKit.xcframework')
      # SwiftPM leaves AppleDouble sidecars on some volumes. Do not mutate
      # the shared cache or copy any unverified files from it after validation.
      run('/usr/bin/rsync', '-a', '--exclude=._*', "#{source}/", "#{copy}/")
      verify(copy, tmp)
      mac = File.join(copy, 'macos-arm64_x86_64')
      %w[UndoKit.framework dSYMs/UndoKit.framework.dSYM].each_with_index do |name, index|
        destination = ENV.fetch("SCRIPT_OUTPUT_FILE_#{index}")
        # Xcode grants write access to the declared bundle path. Move each
        # complete directory into place after verifying its contents.
        File.rename(destination, File.join(tmp, File.basename(name))) if File.exist?(destination)
        File.rename(File.join(mac, name), destination)
      end
    end
  end
end

UndoKit.stage if __FILE__ == $PROGRAM_NAME
