# frozen_string_literal: true

require 'dry-configurable'
require 'dry-monitor'
require 'logger'
require_relative 'environment'
require_relative 'dropped_params'
require_relative 'localization'
require_relative 'tracing'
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

  # The locale of a call that gives none, and the fallback for a missing translation. Nil means `:en`, or
  # `I18n.default_locale` when `i18n` is on. Set it before defining operations: error types are checked
  # against it when they are declared.
  setting :default_locale, default: nil, constructor: ->(value) { value&.to_sym }

  # What happens when a message has no translation in the locale of the call, nor in its parents (`:es` for
  # `:"es-MX"`): `:fallback` uses the default locale; `:raise` raises NextStation::MissingTranslationError,
  # which is handy in tests.
  setting :missing_translation, default: :fallback, constructor: lambda { |value|
    mode = value.to_sym
    unless Localization::MISSING_TRANSLATION_MODES.include?(mode)
      raise ArgumentError, "missing_translation must be one of #{Localization::MISSING_TRANSLATION_MODES.inspect}"
    end

    mode
  }

  # Uses the i18n gem (the Railtie turns it on): `I18n.locale` becomes the locale of a call that gives none,
  # error messages are also looked up under `next_station.errors`, and validation messages come from
  # `I18n.load_path`, so an app can add languages or override them in its own locale files.
  setting :i18n, default: false, constructor: lambda { |value|
    Localization.install_i18n_translations if value
    value ? true : false
  }

  # Hands each line to the logger as a message plus keywords (`logger.info(message, operation:, event:, payload:,
  # ...)`) instead of a rendered String, for loggers that take them: dry-logger, Hanami's logger, SemanticLogger.
  # `log_formatter` is not used then; the logger formats (and filters) the fields. The Hanami integration turns
  # it on.
  setting :structured_logging, default: false, constructor: ->(value) { value ? true : false }

  # Enable/disable default logging subscribers
  setting :logging_enabled, default: true

  # Default logging level (:info, :debug)
  setting :logging_level, default: :info

  # Logs a warning with the names of the params a contract dropped because it does not declare them, which may be a
  # field someone forgot to add. Nil does it in development and test only; true and false, in every environment.
  setting :warn_dropped_params, default: nil

  # Names that warning leaves out, as it prints them (`:commit`, `'address.zip'`). Add yours to the default ones with
  # `config.ignored_dropped_params += [:tracking_id]`.
  setting :ignored_dropped_params, default: DroppedParams::COMMON, constructor: ->(names) { Array(names).freeze }

  # Opens an OpenTelemetry span for every operation and every step (see NextStation::Tracing). It does nothing
  # while the `opentelemetry-api` gem is not loaded; NextStation never depends on it.
  setting :tracing, default: false, constructor: ->(value) { value ? true : false }
end

require_relative 'logging'

# Automatically setup logging if enabled
NextStation::Logging.setup! if NextStation.config.logging_enabled
