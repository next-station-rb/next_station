# frozen_string_literal: true

module NextStation
  class Operation
    # Raised internally to stop the operation flow and return a failure.
    class Halt < StandardError
      # @return [Symbol] The error type.
      attr_reader :type
      # @return [Hash] Keys for message interpolation.
      attr_reader :msg_keys
      # @return [Hash] Additional error details.
      attr_reader :details
      # @return [NextStation::Result::Error] An existing error object.
      attr_reader :error

      # @param type [Symbol] The error type.
      # @param msg_keys [Hash] Keys for message interpolation.
      # @param details [Hash] Additional error details.
      # @param error [NextStation::Result::Error] An existing error object.
      def initialize(type: nil, msg_keys: {}, details: {}, error: nil)
        @type = type
        @msg_keys = msg_keys
        @details = details
        @error = error
      end
    end

    # Defines an error with its messages and optional help URL.
    class ErrorDefinition
      # @return [Symbol] The error type.
      attr_reader :type
      # @return [Hash] Map of locales to message templates.
      attr_reader :messages
      # @return [String, nil] The help URL for this error.
      attr_reader :help_url

      # @param type [Symbol] The error type.
      def initialize(type)
        @type = type
        @messages = {}
        @help_url = nil
      end

      # Adds localized messages for the error.
      # @param hashes [Hash] A hash mapping locale symbols to message templates.
      def message(hashes)
        @messages.merge!(hashes)
      end

      # Sets or returns the help URL for the error.
      # @param url [String, nil] The URL to set.
      # @return [String, nil] The current help URL.
      def help_url(url = nil)
        return @help_url if url.nil?
        raise 'Only one help_url is allowed' if @help_url

        @help_url = url
      end

      # Checks that the error can always be told: it needs a message in the default locale. With `config.i18n`
      # the check waits until the error is built, because its messages may live in the app's locale files.
      # @raise [NextStation::MissingTranslationError]
      def validate!
        return if Localization.i18n?

        default = Localization.default_locale
        return if @messages.key?(default)

        raise NextStation::MissingTranslationError,
              "Error type #{@type.inspect} needs a message in the default locale (#{default.inspect})"
      end

      # Resolves the error message for a locale. For each locale tried (see {NextStation::Localization}), with
      # `config.i18n`, the I18n keys `next_station.errors.<operation>.<type>` and `next_station.errors.<type>`
      # come first, then the messages declared with {#message}.
      # @param locale [Symbol, String]
      # @param msg_keys [Hash]
      # @param scope [String, nil] The operation's key segment (see {NextStation::Localization.scope_for}).
      # @return [String]
      # @raise [NextStation::ErrorMessageError] When the template names a key that `msg_keys` lacks.
      # @raise [NextStation::MissingTranslationError] When no locale has a message for it.
      def resolve_message(locale, msg_keys, scope: nil)
        found = Localization.find(locale.to_sym, "error type #{@type.inspect}") do |candidate|
          template = template_for(candidate, scope)
          [candidate, template] if template
        end
        unless found
          raise NextStation::MissingTranslationError,
                "Error type #{@type.inspect} has no message in #{locale.inspect} nor in the default locale"
        end

        interpolate(*found, msg_keys)
      end

      private

      def template_for(locale, scope)
        keys = ["#{Localization::ERRORS_NAMESPACE}.#{@type}"]
        keys.unshift("#{Localization::ERRORS_NAMESPACE}.#{scope}.#{@type}") if scope
        Localization.i18n_template(keys, locale) || @messages[locale]
      end

      def interpolate(locale, template, msg_keys)
        missing = nil
        message = begin
          template % msg_keys
        rescue KeyError => e
          missing = e.key
        end
        return message unless missing

        # Raised outside the `rescue KeyError` on purpose: its `cause` is then the exception being handled, if
        # any (the one a `rescue_from` matched), not the KeyError.
        raise NextStation::ErrorMessageError,
              "The #{locale} message of error type #{@type.inspect} needs %{#{missing}}, " \
              "but only these keys were given: #{msg_keys.keys.inspect}"
      end
    end

    # DSL for defining multiple errors.
    class ErrorsDSL
      # @return [Hash<Symbol, ErrorDefinition>]
      attr_reader :definitions

      # Initializes a new ErrorsDSL.
      def initialize
        @definitions = {}
      end

      # Defines a new error type.
      # @param type [Symbol] The error type.
      # @yield [ErrorDefinition] The block to configure the error.
      def error_type(type, &block)
        definition = ErrorDefinition.new(type)
        definition.instance_eval(&block) if block_given?
        definition.validate!
        @definitions[type] = definition
      end
    end
  end
end
