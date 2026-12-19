# frozen_string_literal: true

# Runs the NextStation commands of the `hanami` CLI in their own process, from an app's root (see
# generators_spec.rb): ruby run_generators.rb DIR ARGS..., as `hanami ARGS...` would. With `call CONSTANT
# PARAMS_JSON` it boots the app instead, calls a generated operation and prints its outcome as JSON.
require 'json'

dir, *args = ARGV
Dir.chdir(dir)

if args.first == 'call'
  require File.join(dir, 'config/app')
  Hanami.prepare
  NextStation.config.logging_enabled = false
  result = Object.const_get(args[1]).call(JSON.parse(args[2], symbolize_names: true))
  puts JSON.generate(success: result.success?, error_type: result.error&.type)
  exit
end

# As the `hanami` executable: load the CLI, then the gems of the :cli group (NextStation here).
require 'hanami/cli'
require 'next_station'

begin
  Dry::CLI.new(Hanami::CLI).call(arguments: args)
rescue Hanami::CLI::Error => e
  warn e.message
  exit 1
end
