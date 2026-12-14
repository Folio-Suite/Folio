#!/usr/bin/env ruby
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

# The upstream runner inspects its own sources. Ordinary Folio builds need only the binary.
source = ENV['UNDOKIT_SOURCE']
abort 'Set UNDOKIT_SOURCE to an independent UndoKit source checkout for this probe.' if source.to_s.empty?
runner = File.expand_path('scripts/check-undokit-scale.rb', source)
abort 'Expected the UndoKit scale runner' unless File.file?(runner) && !File.identical?(runner, __FILE__)
exec RbConfig.ruby, runner, *ARGV
