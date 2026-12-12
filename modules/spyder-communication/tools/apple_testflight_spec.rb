#!/usr/bin/env ruby
# Convert the isolated linked candidate to the existing signed iOS product.
# Keep original Bundle ID, entitlements, and signing settings; no lab call UI.
require 'yaml'
input, output, *flags = ARGV
abort 'missing input/output/flags' unless input && output && !flags.empty?
spec = YAML.safe_load(File.read(input), aliases: false)
abort 'wrong source spec' unless spec.fetch('name') == 'ConsoleMessengerCandidate'
spec['name'] = 'Console'
console = spec.fetch('targets').fetch('Console')
base = console.fetch('settings').fetch('base')
%w[CODE_SIGNING_ALLOWED CODE_SIGNING_REQUIRED SKIP_INSTALL].each { |k| base.delete(k) }
base['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) SPYDER_MESSENGER_V2'
base['SUPPORTS_MACCATALYST'] = 'NO'
base['OTHER_LDFLAGS'] = ['$(inherited)', *flags]
abort 'missing reviewed bundled network configuration' unless console.fetch('sources').any? { |s| s['path'].end_with?('/SpyderMessengerNetwork.json') && s['buildPhase'] == 'resources' }
File.write(output, YAML.dump(spec))
