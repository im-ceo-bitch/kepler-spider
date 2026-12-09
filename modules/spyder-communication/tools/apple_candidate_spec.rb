#!/usr/bin/env ruby
# Generate a separate unsigned candidate spec. Never modify project.yml.
require 'yaml'
require 'pathname'
abort 'usage: apple_candidate_spec.rb ROOT XCFRAMEWORK OUTPUT [NETWORK_CONFIG]' unless [3, 4].include?(ARGV.length)
root, framework, output, config = ARGV.map { |v| File.expand_path(v) }
abort 'spec must be at repository root' unless File.dirname(output) == root
abort 'framework must exist in .build' unless File.directory?(framework) && framework.start_with?(root + '/.build/') && framework.end_with?('.xcframework')
spec = YAML.safe_load(File.read(File.join(root, 'project.yml')), aliases: false)
abort 'unexpected base project' unless spec.fetch('name') == 'Console'
spec['name'] = 'ConsoleMessengerCandidate'
console = spec.fetch('targets').fetch('Console')
# Explicit source list; never accidentally compile laboratory C stubs or tests.
files = %w[
  modules/spyder-communication/apple/SpyderNativeHost.swift
  modules/spyder-communication/apple/SpyderCommunicationBridge.swift
  modules/spyder-communication/apple/SpyderWalletNativeChannel.swift
  modules/spyder-communication/apple/SpyderMessengerKeyMaterial.swift
  modules/spyder-communication/apple/SpyderMessengerKeychain.swift
  modules/spyder-communication/apple/SpyderWalletIdentityBootstrap.swift
  modules/spyder-communication/apple/SpyderMessengerNetworkConfig.swift
  modules/spyder-communication/apple/SpyderAccountNetwork.swift
  modules/spyder-communication/apple/SpyderMessengerStartup.swift
  modules/spyder-communication/apple/SpyderCallPolicy.swift
  modules/spyder-communication/apple/SpyderForegroundCalls.swift
  modules/spyder-communication/apple/SpyderCallKitAdapter.swift
  modules/spyder-communication/apple/SpyderWebRTCAdapter.swift
  modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift
  modules/spyder-light-node/apple/SpyderCheckpointKeychain.swift
]
files.each do |path|
  abort "missing source: #{path}" unless File.file?(File.join(root, path))
  console.fetch('sources') << { 'path' => path }
end
if config
  abort 'network config must be a staged, reviewed resource in .build' unless File.file?(config) && config.start_with?(root + '/.build/') && File.basename(config) == 'SpyderMessengerNetwork.json'
  console.fetch('sources') << { 'path' => Pathname.new(config).relative_path_from(Pathname.new(root)).to_s, 'buildPhase' => 'resources' }
end
console.fetch('dependencies') << { 'framework' => Pathname.new(framework).relative_path_from(Pathname.new(root)).to_s, 'embed' => false }
base = console.fetch('settings').fetch('base')
# This is a compile/link candidate, not a distribution build.
base['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) SPYDER_MESSENGER_V2 SPYDER_MESSENGER_CALLS'
base['SWIFT_INCLUDE_PATHS'] = '$(inherited) $(SRCROOT)/modules/spyder-communication/include'
base['CODE_SIGNING_ALLOWED'] = 'NO'
base['CODE_SIGNING_REQUIRED'] = 'NO'
base['SKIP_INSTALL'] = 'YES'
File.write(output, YAML.dump(spec))
