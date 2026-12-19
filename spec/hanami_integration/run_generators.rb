# frozen_string_literal: true

# Runs commands against a Hanami app in one process, from its root (see generators_spec.rb):
#
#   ruby run_generators.rb DIR COMMAND --then COMMAND ...
#
# A command is what follows `hanami` (`next_station install`), `call CONSTANT PARAMS_JSON` to boot the app and call
# a generated operation (printing its outcome as JSON), or `rubocop PATHS...`. Their outputs come back as JSON.
require 'stringio'
require_relative '../support/subprocess'

dir, *arguments = ARGV
Dir.chdir(dir)

# As the `hanami` executable: the CLI, then the gems of the :cli group (NextStation here).
require 'hanami/cli'
require 'next_station'

SpecSubprocess.run_batch(arguments) do |command|
  case command.first
  when 'call'
    require File.join(dir, 'config/app')
    Hanami.prepare
    NextStation.config.logging_enabled = false
    result = Object.const_get(command[1]).call(JSON.parse(command[2], symbolize_names: true))
    puts JSON.generate(success: result.success?, error_type: result.error&.type)
  when 'rubocop'
    SpecSubprocess.rubocop(command.drop(1))
  else
    begin
      Dry::CLI.new(Hanami::CLI).call(arguments: command)
    rescue Hanami::CLI::Error => e
      warn e.message
      exit 1
    end
  end
end
