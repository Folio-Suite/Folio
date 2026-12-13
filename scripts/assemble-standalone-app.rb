#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'open3'
require 'tmpdir'
require_relative 'check-standalone-app'

# Assemble each app from the completed products in the standalone build directory.
class StandaloneAppAssembly
  def initialize(app, unsigned: false, identity: nil)
    @output = File.expand_path(app)
    @products = "#{File.dirname(@output)}-inputs"
    @unsigned = unsigned
    @identity = identity
    @name = File.basename(@output, '.app')
  end

  def capture(*command)
    output, error, status = Open3.capture3(*command)
    raise "#{command.first} failed: #{error}" unless status.success?
    output
  end

  def signing_identity
    return @identity if @identity && !@identity.empty?
    output, status = Open3.capture2e('codesign', '-d', '--verbose=4', @source)
    raise output unless status.success?
    identity = output[/^Authority=(.+)$/, 1]
    raise "Cannot determine the original signing identity for #{@source}" unless identity
    identity
  end

  def normalize(binary)
    raise "Missing binary: #{binary}" unless File.file?(binary)
    paths = StandaloneAppCheck.runpaths(capture('otool', '-l', binary))
    external = paths.select { |path| path.start_with?('/') && !path.start_with?('/usr/lib/', '/System/Library/') }
    external.each { |path| capture('install_name_tool', '-delete_rpath', path, binary) }
    !external.empty?
  end

  def sign(path, identity)
    capture('codesign', '--force', '--sign', identity, '--timestamp=none',
            '--preserve-metadata=identifier,entitlements,flags,runtime', path)
  end

  def embed_kits(app, identity)
    frameworks = File.join(app, 'Contents', 'Frameworks')
    raise "Unexpected framework symlink: #{frameworks}" if File.symlink?(frameworks)
    FileUtils.mkdir_p(frameworks)
    StandaloneAppCheck::KITS.each do |kit|
      name = "#{kit}.framework"
      copy = File.join(frameworks, name)
      capture('/usr/bin/ditto', File.join(@products, name), copy)
      normalize(File.join(copy, 'Versions', 'A', kit))
      capture('codesign', '--force', '--sign', identity, '--timestamp=none', copy) unless @unsigned
    end
  end

  def finish(app, identity)
    service = File.join(app, 'Contents', 'XPCServices', "#{@name}XPCService.xpc")
    service_binary = File.join(service, 'Contents', 'MacOS', "#{@name}XPCService")
    service_changed = normalize(service_binary)
    app_binary = File.join(app, 'Contents', 'MacOS', @name)
    normalize(app_binary)
    unless @unsigned
      sign(service, identity) if service_changed
      sign(app, identity)
    end
    StandaloneAppCheck.new(app, unsigned: @unsigned).run
  end

  def run
    @source = File.join(@products, File.basename(@output))
    raise "Missing app: #{@source}" unless StandaloneAppCheck::APPS.include?(@name) && File.directory?(@source)
    identity = signing_identity unless @unsigned
    FileUtils.mkdir_p(File.dirname(@output))
    Dir.mktmpdir('folio-assembly-', File.dirname(@output)) do |stage|
      app = File.join(stage, File.basename(@output))
      capture('/usr/bin/ditto', @source, app)
      embed_kits(app, identity)
      finish(app, identity)
      File.rename(@output, File.join(stage, 'previous')) if File.exist?(@output)
      File.rename(app, @output)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    app = ARGV.shift
    raise 'Usage: ruby scripts/assemble-standalone-app.rb APP [--unsigned] [--identity SIGNER]' unless app
    unsigned = false
    identity = nil
    until ARGV.empty?
      argument = ARGV.shift
      case argument
      when '--unsigned' then unsigned = true
      when '--identity' then identity = ARGV.shift
      else raise "Unknown option: #{argument}"
      end
    end
    StandaloneAppAssembly.new(app, unsigned: unsigned, identity: identity).run
  rescue StandardError => error
    warn error.message
    exit 1
  end
end
