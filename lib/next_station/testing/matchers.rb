# frozen_string_literal: true

module NextStation
  module Testing
    # RSpec matchers for results, fake operations and `publish_log`, included by `require "next_station/rspec"`.
    #
    # Their names carry `operation` so they never clash with dry-monads' `be_success` and `be_failure`, which a
    # Hanami app loads too. When one fails, it says what the result was: the error type, message and details of
    # a failure, the value of a success.
    module Matchers # rubocop:disable Metrics/ModuleLength -- one block per matcher, as RSpec's DSL writes them
      extend ::RSpec::Matchers::DSL

      # @!method be_successful_operation
      #   Passes for a successful result; `with` also matches its value (a matcher such as `include` works).
      #   @example
      #     expect(result).to be_successful_operation
      #     expect(result).to be_successful_operation.with(include(id: 1))
      define :be_successful_operation do
        chain(:with) do |expected|
          @value_given = true
          @expected_value = expected
        end

        match do |actual|
          actual.is_a?(NextStation::Result) && actual.success? &&
            (!@value_given || values_match?(@expected_value, actual.value))
        end

        failure_message do |actual|
          wanted = @value_given ? " with #{description_of(@expected_value)}" : ''
          "expected a successful operation#{wanted}, but #{Testing::Describe.result(actual)}"
        end

        failure_message_when_negated do |actual|
          "expected the operation not to succeed, but #{Testing::Describe.result(actual)}"
        end

        description { @value_given ? "succeed with #{description_of(@expected_value)}" : 'succeed' }
      end

      # @!method be_failed_operation(type = nil)
      #   Passes for a failed result, of `type` when given; `with_message` and `with_details` also match those
      #   (a Regexp or a matcher works).
      #   @example
      #     expect(result).to be_failed_operation(:validation).with_details(include(:email))
      #     expect(result).to be_failed_operation(:not_found).with_message(/not found/)
      define :be_failed_operation do |type = nil| # rubocop:disable Metrics/BlockLength -- a matcher definition
        chain(:with_message) do |expected|
          @message_given = true
          @expected_message = expected
        end

        chain(:with_details) do |expected|
          @details_given = true
          @expected_details = expected
        end

        match do |actual|
          next false unless actual.is_a?(NextStation::Result) && actual.failure?

          error = actual.error
          (type.nil? || error.type == type) &&
            (!@message_given || values_match?(@expected_message, error.message)) &&
            (!@details_given || values_match?(@expected_details, error.details))
        end

        failure_message do |actual|
          "expected #{wanted}, but #{Testing::Describe.result(actual)}"
        end

        failure_message_when_negated do |actual|
          "expected the operation not to fail like that, but #{Testing::Describe.result(actual)}"
        end

        description { wanted.delete_prefix('a ') }

        def wanted
          text = +'a failed operation'
          text << " of type #{expected_as_array.first.inspect}" unless expected_as_array.first.nil?
          text << " with message #{description_of(@expected_message)}" if @message_given
          text << " with details #{description_of(@expected_details)}" if @details_given
          text
        end
      end

      # @!method publish_log(level = nil, message = nil)
      #   Passes when the block logs with `publish_log`, at `level` and with `message` when given (a Regexp or a
      #   matcher works); `with_payload` and `in_step` narrow it further. The logger is left as it is.
      #   @example
      #     expect { result }.to publish_log(:info, /created/).with_payload(include(user_id: 1))
      define :publish_log do |level = nil, message = nil| # rubocop:disable Metrics/BlockLength -- a matcher definition
        supports_block_expectations

        chain(:with_payload) do |expected|
          @payload_given = true
          @expected_payload = expected
        end

        chain(:in_step) { |step| @step = step }

        match do |block|
          @logs = LogCapture.capture(&block)
          @logs.any? { |log| wanted?(log, level, message) }
        end

        match_when_negated do |block|
          @logs = LogCapture.capture(&block)
          @logs.none? { |log| wanted?(log, level, message) }
        end

        failure_message { "expected the block to #{description}, but #{Testing::Describe.logs(@logs)}" }
        failure_message_when_negated { "expected the block not to #{description}, but #{Testing::Describe.logs(@logs)}" }

        description do
          text = +'publish a log'
          text << " at #{level.inspect}" if level
          text << " with message #{description_of(message)}" unless message.nil?
          text << " with payload #{description_of(@expected_payload)}" if @payload_given
          text << " in step #{@step.inspect}" if @step
          text
        end

        def supports_value_expectations?
          false
        end

        def wanted?(log, level, message)
          (level.nil? || log[:level] == level) && (message.nil? || values_match?(message, log[:message])) &&
            narrowed?(log)
        end

        def narrowed?(log)
          (!@payload_given || values_match?(@expected_payload, log[:payload])) &&
            (@step.nil? || log[:step_name] == @step)
        end
      end

      # @!method have_been_called
      #   Passes when a {FakeOperation} was called; `once` and `times(n)` count the calls.
      #   @example expect(create_user).to have_been_called.once
      define :have_been_called do
        chain(:times) { |count| @count = count }
        chain(:once) { @count = 1 }

        match do |fake|
          @calls = Matchers.calls_of(fake)
          @count ? @calls.size == @count : !@calls.empty?
        end

        failure_message { "expected #{actual.class.name} to #{description}, but #{Testing::Describe.calls(@calls)}" }
        failure_message_when_negated do
          "expected #{actual.class.name} not to #{description}, but #{Testing::Describe.calls(@calls)}"
        end

        description { @count ? "have been called #{@count} time#{'s' unless @count == 1}" : 'have been called' }
      end

      # @!method have_been_called_with(params)
      #   Passes when a {FakeOperation} was called with these params (a matcher such as `include` works).
      #   @example expect(create_user).to have_been_called_with(include(email: 'a@b.c'))
      define :have_been_called_with do |params|
        match do |fake|
          @calls = Matchers.calls_of(fake)
          @calls.any? { |call| values_match?(params, call[:params]) }
        end

        failure_message do
          "expected #{actual.class.name} to have been called with #{description_of(params)}, but " \
            "#{Testing::Describe.calls(@calls)}"
        end

        failure_message_when_negated do
          "expected #{actual.class.name} not to have been called with #{description_of(params)}, but " \
            "#{Testing::Describe.calls(@calls)}"
        end
      end

      # @api private
      # @raise [ArgumentError] When `fake` is not a {FakeOperation}.
      def self.calls_of(fake)
        return fake.calls if fake.is_a?(FakeOperation)

        raise ArgumentError, 'have_been_called checks a fake operation (fake_operation, stub_operation), ' \
                             "got #{fake.inspect}"
      end
    end
  end
end
