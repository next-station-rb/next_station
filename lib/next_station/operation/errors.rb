# frozen_string_literal: true

module NextStation
  class Operation
    # Raised internally to stop the operation flow and return a failure.
    #
    # It is not a StandardError on purpose: a step with `rescue => e` (or `rescue StandardError`) must not swallow
    # a Failure from `error!` or from a nested operation and let the flow go on as if it succeeded. Database
    # adapters still roll back on it, since they rescue every Exception.
    #
    # It carries no backtrace (`backtrace` is empty): it is flow control, not a bug, and capturing the stack on every
    # `error!` was the most expensive part of a Failure, above all on JRuby.
    class Halt < Exception # rubocop:disable Lint/InheritException
      NO_BACKTRACE = [].freeze
      private_constant :NO_BACKTRACE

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
        super()
        set_backtrace(NO_BACKTRACE) # a backtrace already set is not captured again by `raise`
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

      # Checks that the error can always be told: it needs a message in the default locale. With an i18n backend
      # (`config.i18n`, or the operation's own) the check waits until the error is built, because its messages may
      # live in the app's locale files.
      # @param deferred [Boolean] Whether an i18n backend may hold the messages.
      # @raise [NextStation::MissingTranslationError]
      def validate!(deferred: Localization.i18n?)
        return if deferred

        default = Localization.default_locale
        return if @messages.key?(default)

        raise NextStation::MissingTranslationError,
              "Error type #{@type.inspect} needs a message in the default locale (#{default.inspect})"
      end

      # Resolves the error message for a locale. For each locale tried (see {NextStation::Localization}), with
      # `config.i18n`, the I18n keys `next_station.errors.<operation>.<type>` (for the operation, then for each
      # parent operation) and `next_station.errors.<type>` come first, then the messages declared with {#message}.
      # @param locale [Symbol, String]
      # @param msg_keys [Hash]
      # @param scopes [Array<String>] Key segments of the operation and of its ancestors, the most specific
      #   first (see {NextStation::Localization.scopes_for}).
      # @param backend [#template, nil] The operation's i18n backend (see NextStation::Localization).
      # @return [String]
      # @raise [NextStation::ErrorMessageError] When the template names a key that `msg_keys` lacks.
      # @raise [NextStation::MissingTranslationError] When no locale has a message for it.
      def resolve_message(locale, msg_keys, scopes: [], backend: Localization.default_backend)
        found = Localization.find(locale.to_sym, "error type #{@type.inspect}", backend) do |candidate|
          template = template_for(candidate, scopes, backend)
          [candidate, template] if template
        end
        unless found
          raise NextStation::MissingTranslationError,
                "Error type #{@type.inspect} has no message in #{locale.inspect} nor in the default locale"
        end

        interpolate(*found, msg_keys)
      end

      # Whether the locale, or one of its parents, has a message of its own, without falling back to the default.
      # @param locale [Symbol, String]
      # @param scopes [Array<String>] See {#resolve_message}.
      # @param backend [#template, nil]
      # @return [Boolean]
      def message?(locale, scopes: [], backend: Localization.default_backend)
        Localization.candidates(locale).any? { |candidate| template_for(candidate, scopes, backend) }
      end

      private

      def template_for(locale, scopes, backend)
        keys = scopes.map { |scope| "#{Localization::ERRORS_NAMESPACE}.#{scope}.#{@type}" }
        keys << "#{Localization::ERRORS_NAMESPACE}.#{@type}"
        Localization.i18n_template(keys, locale, backend) || @messages[locale]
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
      # @param deferred [Boolean] See {ErrorDefinition#validate!}.
      def initialize(deferred: Localization.i18n?)
        @definitions = {}
        @deferred = deferred
      end

      # Defines a new error type.
      # @param type [Symbol] The error type.
      # @yield [ErrorDefinition] The block to configure the error.
      def error_type(type, &block)
        definition = ErrorDefinition.new(type)
        definition.instance_eval(&block) if block_given?
        definition.validate!(deferred: @deferred)
        @definitions[type] = definition
      end
    end
  end
end
