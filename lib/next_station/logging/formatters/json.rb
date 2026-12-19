# frozen_string_literal: true

require 'logger'
require 'json'

module NextStation
  module Logging
    module Formatter
      # A custom logger formatter that outputs log entries as JSON objects.
      #
      # This formatter is designed to work with the standard `Logger` class.
      # It structures log messages into a JSON format that includes severity, timestamp,
      # process ID, and structured data from the operation. It also includes the `trace_id` and
      # `span_id` of the current OpenTelemetry span, looked up on every line, so it works whichever gem
      # loads first (see NextStation::Tracing).
      class Json < Logger::Formatter
        # Formats the log entry into a JSON string.
        #
        # @param severity [String] The log severity (e.g., 'INFO', 'WARN').
        # @param time [Time] The timestamp of the log event.
        # @param _progname [String] The program name (unused).
        # @param msg [String, Hash] The log message. If a Hash, it is treated as
        #   structured data with keys like `:message`, `:payload`, and `:operation`.
        #   If a String, it becomes the value of the `:message` key.
        # @return [String] The formatted log entry as a JSON string, terminated
        #   with a newline character.
        def call(severity, time, _progname, msg)
          data = msg.is_a?(Hash) ? msg : { message: msg.to_s }

          log_entry = {
            level: severity,
            time: time.utc.strftime('%Y-%m-%dT%H:%M:%S.%6N'),
            pid: Process.pid,
            origin: build_origin(data),
            message: data[:message]
          }

          add_payload_to_log_entry(log_entry, data) if data[:payload]

          log_entry.merge!(Tracing.current_ids)

          # Compact the hash to remove nil values and ensure a newline
          JSON.generate(log_entry.compact) << "\n"
        end

        private

        # Adds the payload to the log entry if it is not empty.
        def add_payload_to_log_entry(log_entry, data)
          return unless data[:payload]

          log_entry[:payload] = data[:payload] unless data[:payload].empty?
        end

        # Constructs the origin hash, returning nil if no origin data is present.
        # This prevents an empty "origin": {} from appearing in the logs.
        def build_origin(data)
          origin = {}
          origin[:operation] = data[:operation] if data[:operation]
          origin[:event] = data[:event_kind] if data[:event_kind]
          origin[:step_name] = data[:step_name] if data[:step_name]
          origin[:step_attempt] = data[:step_attempt] if data[:step_attempt]
          origin[:call_id] = data[:call_id] if data[:call_id]
          origin[:parent_call_id] = data[:parent_call_id] if data[:parent_call_id]

          origin.empty? ? nil : origin
        end
      end
    end
  end
end
