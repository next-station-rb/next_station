# frozen_string_literal: true

require_relative 'logging/subscribers/operation'
require_relative 'logging/subscribers/step'
require_relative 'logging/subscribers/custom'

module NextStation
  # Entry point for logging configuration and setup.
  #
  # NextStation owns the format of its lines (`config.log_formatter`); the host owns the logger (`config.logger`)
  # and its envelope. Each event is rendered to a String before it reaches the logger, so any logger works,
  # `Rails.logger` included, and the logger's own formatter is never replaced.
  module Logging
    # Logger formatter that writes the message as is: for a logger whose only content is NextStation lines.
    PLAIN_FORMATTER = proc { |_severity, _time, _progname, message| "#{message}\n" }

    # Origin field => entry key.
    ORIGIN_KEYS = { operation: :operation, event: :event_kind, step_name: :step_name, step_attempt: :step_attempt,
                    call_id: :call_id, parent_call_id: :parent_call_id }.freeze

    # Initializes the default logging subscribers.
    # @param monitor [Dry::Monitor::Notifications] The monitor to subscribe to.
    # @return [void]
    def self.setup!(monitor = NextStation.config.monitor)
      Subscribers::Operation.subscribe(monitor)
      Subscribers::Step.subscribe(monitor)
      Subscribers::Custom.subscribe(monitor)
    end

    # Builds a logger that writes NextStation lines with nothing around them (one JSON object per line in
    # production, for instance). This is the default logger, on STDOUT.
    # @param io [IO, String] Anything `Logger.new` accepts.
    # @return [Logger]
    def self.build_logger(io = $stdout)
      Logger.new(io).tap { |logger| logger.formatter = PLAIN_FORMATTER }
    end

    # The default formatters keep no state, so every line reuses them instead of building one.
    DEFAULT_CONSOLE = Formatter::Console.new
    DEFAULT_JSON = Formatter::Json.new
    private_constant :DEFAULT_CONSOLE, :DEFAULT_JSON

    # The formatter that renders NextStation lines: `config.log_formatter`, or by default `Console` in development
    # and `Json` anywhere else.
    # @return [#call]
    def self.formatter
      NextStation.config[:log_formatter] ||
        (NextStation.config[:environment].development? ? DEFAULT_CONSOLE : DEFAULT_JSON)
    end

    # Renders an entry for `logger`. A logger that already has a NextStation formatter (the 0.x way of configuring
    # it) gets the Hash, so the line is not rendered twice.
    # @param level [Symbol]
    # @param entry [Hash]
    # @param logger [Logger]
    # @return [String, Hash]
    def self.render(level, entry, logger)
      return entry if logger.respond_to?(:formatter) && nextstation_formatter?(logger.formatter)

      formatter.call(level.to_s.upcase, Time.now, nil, entry).chomp
    end

    # The fields of an entry for a structured logger (see `config.structured_logging`): the same ones the Json
    # formatter writes, with the origin keys at the top level. The params are never among them.
    # @param entry [Hash]
    # @return [Hash{Symbol => Object}]
    def self.structured_fields(entry)
      fields = origin(entry) || {}
      payload = entry[:payload]
      fields[:payload] = payload if payload && !payload.empty?
      fields.merge!(Tracing.current_ids)
    end

    # Where an entry comes from (operation, event, step, call ids), or nil when it says nothing about it.
    # @param entry [Hash]
    # @return [Hash{Symbol => Object}, nil]
    def self.origin(entry)
      origin = nil
      ORIGIN_KEYS.each do |key, source|
        value = entry[source]
        (origin ||= {})[key] = value if value
      end
      origin
    end

    def self.nextstation_formatter?(formatter)
      formatter.is_a?(Formatter::Json) || formatter.is_a?(Formatter::Console)
    end
    private_class_method :nextstation_formatter?
  end
end
