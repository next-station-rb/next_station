# frozen_string_literal: true

module NextStation
  # Holds the mutable state during operation execution.
  #
  # It wraps a data hash and provides access to params and context.
  class State
    # The data Hash methods a step uses, written out instead of delegated with Forwardable: steps call `[]` and
    # `[]=` all the time, and a plain method is several times cheaper than a generated delegator, on YJIT and JRuby.

    # @param key [Object]
    # @return [Object, nil]
    def [](key) = @data[key]

    # @param key [Object]
    # @param value [Object]
    # @return [Object] The value.
    def []=(key, value)
      @data[key] = value
    end

    # @see Hash#fetch
    def fetch(...) = @data.fetch(...)

    # @param key [Object]
    # @return [Boolean]
    def key?(key) = @data.key?(key)

    # @param key [Object]
    # @return [Boolean]
    def has_key?(key) = @data.key?(key) # rubocop:disable Naming/PredicatePrefix -- the Hash method it mirrors

    # @see Hash#to_h
    def to_h(&) = @data.to_h(&)

    # @see Hash#merge
    def merge(...) = @data.merge(...)

    # @see Hash#merge!
    def merge!(...) = @data.merge!(...)

    # @return [Hash] The execution context.
    attr_reader :context
    # @return [Integer] The attempt number of the current step.
    attr_reader :step_attempt
    # @return [Symbol, nil] The name of the current step being executed.
    attr_reader :current_step
    # The locale of the run: `context[:locale]`, then the current locale of the operation's i18n backend
    # (`I18n.locale` with `config.i18n`), then the default locale (see NextStation::Localization). Messages are built in it, and nested operations inherit it.
    # @return [Symbol]
    attr_reader :locale

    # @param params [Hash] Initial parameters.
    # @param context [Hash] Shared context (immutable).
    # @param i18n_backend [#locale, nil] Gives the current locale (see NextStation::Localization).
    # @raise [ArgumentError] When the context uses the `:lang` key of NextStation 0.x.
    def initialize(params = {}, context = {}, plugins = [], i18n_backend: Localization.default_backend)
      @context = context.dup.freeze
      @locale = Localization.current(@context, i18n_backend)
      @data = { params: unwrap_params(params).dup }
      @step_attempt = 1
      @current_step = nil
      extend_with_plugins(plugins)
    end

    # Sets the current attempt number for the active step.
    # @param value [Integer]
    def set_step_attempt(value)
      @step_attempt = value
    end
    
    # Sets the name of the current step.
    # @param value [Symbol, nil]
    def set_current_step(value)
      @current_step = value
    end

    # Returns the input parameters.
    # @return [Hash]
    def params
      @data[:params]
    end

    private

    def unwrap_params(params)
      if params.is_a?(Hash) && params.key?(:params) && params.keys.size == 1
        params[:params]
      else
        params
      end
    end

    def extend_with_plugins(plugins)
      plugins.each do |mod|
        extend mod::State if mod.const_defined?(:State)
      end
    end
  end
end
