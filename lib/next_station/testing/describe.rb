# frozen_string_literal: true

module NextStation
  module Testing
    # Describes results, logs and calls for the failure messages of {Matchers}.
    # @api private
    module Describe
      module_function

      # @param actual [Object]
      # @return [String]
      def result(actual)
        return "got #{format(actual)}, which is not a NextStation::Result" unless actual.is_a?(NextStation::Result)
        return "it succeeded with #{format(actual.value)}" if actual.success?

        error = actual.error
        text = +"it failed with #{error.type.inspect}: #{error.message.inspect}"
        text << "\n  details: #{format(error.details)}" unless error.details.empty?
        text
      end

      # @param logs [Array<Hash>]
      # @return [String]
      def logs(logs)
        return 'nothing was logged' if logs.empty?

        lines = logs.map do |log|
          "  #{log[:level].inspect} #{log[:message].inspect} (step #{log[:step_name].inspect}, " \
            "payload #{format(log[:payload])})"
        end
        "it logged:\n#{lines.join("\n")}"
      end

      # @param calls [Array<Hash>]
      # @return [String]
      def calls(calls)
        return 'it was never called' if calls.empty?

        "it was called with:\n#{calls.map { |call| "  #{format(call[:params])}" }.join("\n")}"
      end

      def format(object)
        ::RSpec::Support::ObjectFormatter.format(object)
      end
    end
  end
end
