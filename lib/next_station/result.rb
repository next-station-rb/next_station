# frozen_string_literal: true

module NextStation
  # Represents the result of an operation.
  #
  # Results support pattern matching:
  #
  # @example
  #   case CreateUser.new.call(params)
  #   in NextStation::Result::Success(value:)
  #     # ...
  #   in NextStation::Result::Failure(type: :email_taken, message:)
  #     # ...
  #   in NextStation::Result::Failure(error:)
  #     # ...
  #   end
  class Result
    # @example result.success? => true
    # @example result.success? => false
    # @return [Boolean] true if the result is a success.
    def success?
      false
    end

    # @example result.failure? => true
    # @example result.failure? => false
    # @return [Boolean] true if the result is a failure.
    def failure?
      false
    end

    # @return [Object, nil] The value of a successful result.
    def value
      nil
    end

    # @see NextStation::Result::Error
    # @example result.error => #<NextStation::Result::Error: ...>
    # @example Example methods inside of an NextStation::Result::Error
    #   result.error.type
    #   result.error.message
    #   result.error.details
    # @return [NextStation::Result::Error, nil] The error object if it's a failure.
    def error
      nil
    end

    # Represents a successful operation result.
    class Success < Result
      # @param value [Object] The result value.
      # @param schema [Class, nil] The Dry::Struct schema to validate against.
      # @param enforced [Boolean] Whether schema validation is enforced.
      def initialize(value, schema: nil, enforced: false)
        @raw_value = value
        @schema = schema
        @enforced = enforced
        @validated_value = nil
      end

      def value
        if @enforced && @schema.nil?
          raise NextStation::Error, 'Result schema enforcement is enabled but no result_schema is defined.'
        end

        return @raw_value unless @enforced && @schema

        @value ||= begin
          @schema.new(@raw_value)
        rescue StandardError => e
          raise NextStation::ResultShapeError, e.message
        end
      end

      def success?
        true
      end

      # @example in NextStation::Result::Success(value)
      # @return [Array(Object)]
      def deconstruct
        [value]
      end

      # Builds `value` only when the pattern asks for it, so a `Success` pattern without keys never runs the
      # result schema.
      # @example in NextStation::Result::Success(value: { id: })
      # @param keys [Array<Symbol>, nil]
      # @return [Hash{Symbol => Object}]
      def deconstruct_keys(keys)
        return {} if keys && !keys.include?(:value)

        { value: value }
      end
    end

    # Represents a failed operation result.
    class Failure < Result
      attr_reader :error

      # @param error [NextStation::Result::Error]
      def initialize(error)
        @error = error
      end

      def failure?
        true
      end

      # @example in NextStation::Result::Failure(error)
      # @return [Array(NextStation::Result::Error)]
      def deconstruct
        [error]
      end

      # Exposes the error itself and, for shorter patterns, its fields.
      # @example in NextStation::Result::Failure(type: :not_found)
      # @example in NextStation::Result::Failure(error: { type: :validation, details: })
      # @param _keys [Array<Symbol>, nil]
      # @return [Hash{Symbol => Object}]
      def deconstruct_keys(_keys)
        { error: error, **error.to_h }
      end
    end

    # Structured error information.
    class Error
      # The error type.
      # @example :invalid_input
      # @example :not_found
      # @example :email_taken
      # @return [Symbol]
      attr_reader :type

      # The locale {#message} was written in: the locale of the call (see NextStation::Localization).
      # @return [Symbol, nil]
      attr_reader :locale

      # An optional URL to help the end user resolve the error.
      # @example "https://example.com/help/invalid_input"
      # @return [String, nil]
      attr_reader :help_url

      # Additional error details.
      # @example { age: ["must be greater than 18"] }
      # @example { existing_email: true }
      # @return [Hash]
      attr_reader :details
      # @return [Hash]
      attr_reader :msg_keys

      # @param type [Symbol]
      # @param message [String, nil]
      # @param help_url [String, nil]
      # @param details [Hash]
      # @param msg_keys [Hash]
      # @param locale [Symbol, nil] The locale `message` is in.
      # @param translator [#call, nil] Builds the message in another locale (receives the locale).
      def initialize(type:, message: nil, help_url: nil, details: {}, msg_keys: {}, locale: nil, translator: nil)
        @type = type
        @message = message
        @help_url = help_url
        @details = details
        @msg_keys = msg_keys
        @locale = locale&.to_sym
        @translator = translator
      end

      # A human-readable message describing the error, in the locale of the call. Give a locale to build it in
      # another one, for instance to log in English what the client read in Spanish. Only the message changes:
      # `details` (and `%{errors}` in a validation message) stay in the locale of the call.
      # @example error.message # => "El correo ya existe"
      # @example error.message(:en) # => "Email is already taken"
      # @param locale [Symbol, String, nil]
      # @return [String, nil]
      # @raise [NextStation::MissingTranslationError] See NextStation::Localization.
      def message(locale = nil)
        return @message if locale.nil? || @translator.nil? || locale.to_sym == @locale

        @translator.call(locale.to_sym)
      end

      # @return [Hash{Symbol => Object}]
      def to_h
        { type: type, message: message, help_url: help_url, details: details, msg_keys: msg_keys, locale: locale }
      end

      # @example in { type: :validation, details: }
      # @param _keys [Array<Symbol>, nil]
      # @return [Hash{Symbol => Object}]
      def deconstruct_keys(_keys)
        to_h
      end
    end
  end
end
