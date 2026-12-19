# frozen_string_literal: true

require 'dry-configurable'
require 'dry-monitor'
require 'logger'
require_relative 'environment'
require_relative 'logging/formatters/json'
require_relative 'logging/formatters/console'

module NextStation
  extend Dry::Configurable

  # Define the environment
  setting :environment, default: Environment.new, constructor: ->(v) {
    if v.is_a?(String)
      env = Environment.new
      env.current = v
      env
    else
      v
    end
  }

  # Define the monitor
  setting :monitor, default: (
    monitor = Dry::Monitor::Notifications.new(:next_station)
    monitor.register_event('operation.start')
    monitor.register_event('operation.stop')
    monitor.register_event('operation.error')
    monitor.register_event('step.start')
    monitor.register_event('step.stop')
    monitor.register_event('step.retry')
    monitor.register_event('log.custom')
    monitor
  )

  # The logger NextStation writes to. The default writes bare lines to STDOUT; with Rails, the Railtie sets
  # `Rails.logger` unless you choose another one.
  setting :logger, default: (
    logger = Logger.new($stdout)
    logger.formatter = proc { |_severity, _time, _progname, message| "#{message}\n" }
    logger
  )

  # How NextStation renders its lines (anything with `call(severity, time, progname, entry)`). Nil picks
  # `Formatter::Console` in development and `Formatter::Json` anywhere else.
  setting :log_formatter, default: nil

  # Runs `transaction` blocks and `after_commit` callbacks (see NextStation::Transactions). With Rails and
  # ActiveRecord, the Railtie sets NextStation::Transactions::ActiveRecordAdapter.
  setting :transaction_adapter, default: nil

  # Enable/disable default logging subscribers
  setting :logging_enabled, default: true

  # Default logging level (:info, :debug)
  setting :logging_level, default: :info
end

require_relative 'logging'

# Automatically setup logging if enabled
NextStation::Logging.setup! if NextStation.config.logging_enabled
