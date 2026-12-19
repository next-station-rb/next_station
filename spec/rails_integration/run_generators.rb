# frozen_string_literal: true

# Runs a NextStation generator in its own process (see generators_spec.rb), so Rails never leaks into the rest of
# the suite: ruby run_generators.rb DIR install|operation ARGS..., or DIR call CONSTANT PARAMS_JSON to load the
# generated operations and call one, printing its outcome as JSON on the last line.
require 'json'
require 'rails/generators'
require 'next_station'
require 'generators/next_station/install/install_generator'
require 'generators/next_station/operation/operation_generator'

dir, command, *args = ARGV
case command
when 'install'
  NextStation::Generators::InstallGenerator.start(args, destination_root: dir)
when 'operation'
  NextStation::Generators::OperationGenerator.start(args, destination_root: dir)
when 'call'
  NextStation.config.logging_enabled = false
  files = Dir[File.join(dir, 'app/operations/**/*.rb')]
          .sort_by { |file| file.end_with?('/application_operation.rb') ? 0 : 1 }
  files.each { |file| require file }
  result = Object.const_get(args[0]).call(JSON.parse(args[1], symbolize_names: true))
  puts JSON.generate(success: result.success?, error_type: result.error&.type)
else
  abort "unknown command #{command}"
end
