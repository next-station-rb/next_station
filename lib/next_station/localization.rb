# frozen_string_literal: true

require_relative 'localization/backends'

module NextStation
  # Picks the locale of a run and finds the texts NextStation builds for it (error messages and validation
  # details). Every lookup follows the same order:
  #
  # 1. the locale asked for, then its parents (`:"es-MX"`, then `:es`);
  # 2. unless `config.missing_translation` is `:raise`, the default locale and its parents, then `:en` (the
  #    language of the built-in messages).
  #
  # The current locale and the app's error messages come from an i18n backend: the operation's own (see
  # {Configurable}; the Hanami integration gives each operation the `"i18n"` component of its slice), else the
  # global I18n with `config.i18n` ({GlobalI18n}), else none.
  # @api private
  module Localization
    # Validation messages shipped with the gem, in English and Spanish.
    TRANSLATIONS_PATH = File.expand_path('config/errors.yml', __dir__)
    # Top key of the validation messages (see {TRANSLATIONS_PATH}).
    VALIDATION_NAMESPACE = 'next_station_validations'
    # Top key of error messages looked up through I18n.
    ERRORS_NAMESPACE = 'next_station.errors'
    # Values `config.missing_translation` accepts.
    MISSING_TRANSLATION_MODES = %i[fallback raise].freeze

    module_function

    # @return [Boolean] Whether texts are looked up through the i18n gem (`config.i18n`).
    def i18n?
      NextStation.config[:i18n] && defined?(::I18n) ? true : false
    end

    # @return [GlobalI18n, nil] The backend of operations without one of their own.
    def default_backend
      GlobalI18n if i18n?
    end

    # @param operation_class [Class, nil]
    # @return [#template, nil] The operation's backend, else {default_backend}.
    def backend_for(operation_class)
      operation_class&.i18n_backend || default_backend
    end

    # @param backend [#default_locale, nil]
    # @return [Symbol] `config.default_locale`; when unset, the backend's default locale, else `:en`.
    def default_locale(backend = default_backend)
      NextStation.config[:default_locale] || backend&.default_locale&.to_sym || :en
    end

    # The locale of a run: `context[:locale]`, then the backend's current locale, then {default_locale}.
    # @param context [Hash]
    # @param backend [#locale, nil]
    # @return [Symbol]
    # @raise [ArgumentError] When the context still uses the `:lang` key of NextStation 0.x.
    def current(context, backend = default_backend)
      if context.key?(:lang)
        raise ArgumentError, 'The :lang context key was renamed to :locale (e.g. `call(params, locale: :es)`)'
      end

      (context[:locale] || backend&.locale || default_locale(backend)).to_sym
    end

    # @example candidates(:"es-MX") # => [:"es-MX", :es]
    # @param locale [Symbol, String]
    # @return [Array<Symbol>] The locale, then its parents.
    def candidates(locale)
      parts = locale.to_s.split('-')
      parts.length.downto(1).map { |size| parts.first(size).join('-').to_sym }
    end

    # Yields each locale to try, in the order described in {Localization}, and returns the first value the
    # block gives that is not nil.
    # @param locale [Symbol] The locale asked for.
    # @param subject [String] What is being translated, for the error message.
    # @param backend [#default_locale, nil] Gives the default locale.
    # @yieldparam candidate [Symbol]
    # @return [Object, nil] Nil when no locale had it.
    # @raise [NextStation::MissingTranslationError] With `missing_translation: :raise`, when neither the locale
    #   nor its parents have it.
    def find(locale, subject, backend = default_backend, &block)
      found = first_found(candidates(locale), &block)
      return found unless found.nil?
      if NextStation.config[:missing_translation] == :raise
        raise NextStation::MissingTranslationError, "No #{locale.inspect} translation for #{subject}"
      end

      first_found((candidates(default_locale(backend)) + [:en]).uniq, &block)
    end

    # @return [Object, nil] The first value the block gives that is not nil.
    def first_found(locales)
      locales.each do |candidate|
        found = yield(candidate)
        return found unless found.nil?
      end
      nil
    end

    # @param keys [Array<String>] I18n keys, most specific first.
    # @param locale [Symbol]
    # @param backend [#available?, #template, nil]
    # @return [String, nil] The raw template (not interpolated) of the first key the locale defines. The
    #   backend's own fallbacks are skipped: {find} decides which locale comes next.
    def i18n_template(keys, locale, backend = default_backend)
      return unless backend&.available?(locale)

      keys.each do |key|
        value = backend.template(key, locale)
        return value if value
      end
      nil
    end

    # @param operation_class [Class]
    # @return [String, nil] The key segment of an operation (`Users::CreateUser` gives `users/create_user`).
    def scope_for(operation_class)
      name = operation_class.name
      return unless name

      name.gsub('::', '/')
          .gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2')
          .gsub(/([a-z\d])([A-Z])/, '\1_\2')
          .downcase
    end

    # Key segments of an operation and of its parent operations, the most specific first, so a subclass finds
    # the messages written for its parent. Anonymous classes have none.
    # @param operation_class [Class]
    # @return [Array<String>]
    def scopes_for(operation_class)
      scopes = []
      klass = operation_class
      while klass.is_a?(Class) && klass < NextStation::Operation
        scope = scope_for(klass)
        scopes << scope if scope
        klass = klass.superclass
      end
      scopes
    end

    # Localized validation errors of a failed contract result.
    # @param result [Dry::Validation::Result]
    # @param locale [Symbol]
    # @return [Dry::Validation::MessageSet] In the first locale that has every message; when none has them,
    #   the contract's own default locale.
    # @raise [NextStation::MissingTranslationError] See {find}.
    def validation_errors(result, locale)
      found = find(locale, 'the validation messages') { |candidate| validation_errors_in(result, candidate) }
      found || result.errors
    end

    # @return [Dry::Validation::MessageSet, nil] Nil when the locale lacks one of the messages.
    def validation_errors_in(result, locale)
      return unless validation_locale?(locale)

      errors = result.errors(locale: locale)
      errors.to_h # messages are built lazily: a missing one raises here
      errors
    rescue Dry::Schema::MissingMessageError
      nil
    end

    # @param errors [Enumerable<#path, #text>]
    # @return [String] One line for `%{errors}` in a message template: `name must be filled; address.city is missing`.
    def validation_sentence(errors)
      errors.map { |error| [error.path.join('.'), error.text].reject(&:empty?).join(' ') }.join('; ')
    end

    # Points a contract's messages at the gem's translations: the i18n gem with `config.i18n` (so an app can
    # add or override them in its own locale files), else the gem's YAML file.
    # @param messages [Dry::Configurable::Config] A contract's `config.messages`.
    def configure_validation_messages(messages)
      messages.top_namespace = VALIDATION_NAMESPACE
      return use_i18n_validation_messages(messages) if i18n?

      messages.backend = :yaml
      messages.load_paths << TRANSLATIONS_PATH
    end

    # Adds the validation message files of an i18n backend (its optional `validation_load_paths`) to a contract's
    # messages, after the gem's, so they override its texts and can add languages. Only with the gem's YAML
    # messages: with `config.i18n` they all come from `I18n.load_path`.
    # @param messages [Dry::Configurable::Config] A contract's `config.messages`.
    # @param backend [#validation_load_paths, nil]
    def add_validation_load_paths(messages, backend)
      return if i18n? || !backend.respond_to?(:validation_load_paths)

      paths = backend.validation_load_paths
      # A new Set: the current one may be shared with the parent contract's config.
      messages.load_paths = messages.load_paths + paths unless paths.empty?
    end

    # @param messages [Dry::Configurable::Config]
    def use_i18n_validation_messages(messages)
      install_i18n_translations
      messages.backend = :i18n
      # Everything comes from I18n.load_path. Left in place, the default paths would make dry-schema copy its
      # English messages straight into the I18n backend (over the app's, and lost on `I18n.reload!`) and freeze
      # `I18n.available_locales`.
      messages.load_paths = Set.new
    end

    # Adds the gem's translations to `I18n.load_path`, first, so any file loaded after it (the app's) wins.
    def install_i18n_translations
      require 'i18n'
      return if ::I18n.load_path.any? { |path| path.to_s == TRANSLATIONS_PATH }

      ::I18n.load_path.unshift(TRANSLATIONS_PATH)
      backend = ::I18n.backend
      backend.reload! if backend.respond_to?(:initialized?) && backend.initialized?
    end

    # With the yaml backend every locale is worth a try (a missing one raises MissingMessageError). With I18n,
    # a locale is only tried when it has validation messages of its own, because dry-schema would otherwise
    # answer in `I18n.default_locale` without saying so.
    def validation_locale?(locale)
      return true unless i18n?

      ::I18n.locale_available?(locale) &&
        ::I18n.exists?("#{VALIDATION_NAMESPACE}.errors", locale: locale, fallback: false)
    end
  end
end
