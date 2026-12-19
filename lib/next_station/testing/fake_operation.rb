# frozen_string_literal: true

module NextStation
  module Testing
    # Stands in for an operation in a test, so the operation under test can be checked in isolation: inject it
    # where the real one would go (`deps:`, Hanami's `Deps`) and give it its answer.
    #
    # It is checked against the operation it replaces, as `instance_double` is against a class: it can only fail
    # with an error type that operation declares, its message is built from that operation's definition (and
    # i18n), and a success value must fit that operation's `result_schema`, if any. When the real operation
    # changes, the test breaks instead of passing against an answer the real one can no longer give.
    #
    # Each fake records its calls, under a lock, so it can be shared by threads.
    #
    # @example
    #   create_user = NextStation::Testing::FakeOperation.for(Users::CreateUser).new
    #   create_user.failing(:email_taken, msg_keys: { email: 'a@b.c' })
    #   result = Users::Register.call(params, deps: { create_user: create_user })
    #   create_user.calls # => [{ params: { email: 'a@b.c' }, context: { locale: :en } }]
    # @see NextStation::Testing::Helpers#fake_operation
    class FakeOperation
      # Raised when a fake is called before it was given an answer.
      class NotConfiguredError < NextStation::Error; end

      class << self
        # @return [Class, nil] The operation this fake class stands for.
        attr_reader :operation_class

        # A fake class for one operation. `call_operation` asks the class of the operation it calls for its
        # error definitions, so a fake answers with those of the real operation.
        # @param operation_class [Class] A subclass of {NextStation::Operation}.
        # @return [Class]
        # @raise [ArgumentError] When it is not an operation class.
        def for(operation_class)
          unless operation_class.is_a?(Class) && operation_class < NextStation::Operation
            raise ArgumentError, "A fake operation stands for an operation class, got #{operation_class.inspect}"
          end

          Class.new(self) { @operation_class = operation_class }
        end

        # @return [Hash{Symbol => NextStation::Operation::ErrorDefinition}] Those of the real operation.
        def error_definitions
          operation_class.error_definitions
        end

        # @return [String]
        def name
          "Fake(#{operation_class&.name || 'AnonymousOperation'})"
        end
        alias to_s name
        alias inspect name
      end

      def initialize
        raise ArgumentError, 'Build a fake with FakeOperation.for(SomeOperation).new' unless operation_class

        @lock = Mutex.new
        @calls = []
        @answer = nil
      end

      # @return [Class] The operation this fake stands for.
      def operation_class
        self.class.operation_class
      end

      # Answers every call with a success.
      # @param value [Object] What the real operation would leave in its result key.
      # @return [self]
      # @raise [NextStation::ResultShapeError] When the real operation enforces a `result_schema` the value does
      #   not fit.
      def succeeding(value = nil)
        success(value).value # builds the schema now, so a bad value fails where the fake is set up
        answer(:success, value)
      end

      # Answers every call with a failure of a type the real operation declares, with its message.
      # @param type [Symbol]
      # @param msg_keys [Hash] Filled into the message, as with `error!`.
      # @param details [Hash]
      # @return [self]
      # @raise [ArgumentError] When the real operation does not declare the type.
      # @raise [NextStation::ErrorMessageError] When the message needs keys `msg_keys` does not give.
      def failing(type, msg_keys: {}, details: {})
        unless operation_class.error_definitions.key?(type)
          raise ArgumentError, "#{operation_class.name || 'The operation'} declares no error type #{type.inspect} " \
                               "(it declares #{operation_class.error_definitions.keys.map(&:inspect).join(', ')})"
        end

        failure(type, msg_keys, details, Localization.default_locale(backend)) # checks the message now
        answer(:failure, type, msg_keys, details)
      end

      # Raises on every call, as an operation does with an exception it does not rescue (a bug).
      # @param exception [Class, Exception]
      # @param message [String, nil]
      # @return [self]
      def raising(exception = RuntimeError, message = nil)
        answer(:raise, exception, message)
      end

      # Records the call and gives the answer.
      # @param params [Hash]
      # @param context [Hash] Its `:locale` is the language of a failure message, as in a real call.
      # @return [NextStation::Result]
      # @raise [NotConfiguredError] When the fake has no answer yet.
      def call(params = {}, context = {})
        kind, *args = @lock.synchronize do
          @calls << { params: params, context: context }.freeze
          @answer
        end

        respond(kind, args, context)
      end

      # @return [Array<Hash{Symbol => Hash}>] Each call's `params` and `context`, the first one first.
      def calls
        @lock.synchronize { @calls.dup }
      end

      # @return [Boolean]
      def called?
        !calls.empty?
      end

      # @return [String]
      def inspect
        "#<#{self.class.name} calls=#{calls.size}>"
      end

      private

      def respond(kind, args, context)
        case kind
        when :success then success(*args)
        when :failure then failure(*args, Localization.current(context, backend))
        when :raise then raise(*args.compact)
        else raise NotConfiguredError, "#{self.class.name} was called but has no answer: give it one with " \
                                       'succeeding, failing or raising'
        end
      end

      def answer(*answer)
        @lock.synchronize { @answer = answer.freeze }
        self
      end

      def backend
        Localization.backend_for(operation_class)
      end

      def success(value)
        Result::Success.new(value, schema: operation_class.result_class, enforced: operation_class.schema_enforced?)
      end

      def failure(type, msg_keys, details, locale)
        Operation::Lifecycle.build_failure(operation_class, type, locale, msg_keys: msg_keys, details: details)
      end
    end
  end
end
