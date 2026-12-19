# frozen_string_literal: true

module NextStation
  module Localization
    # The global I18n as an i18n backend. A backend answers four methods: `locale` and `default_locale` (Symbols),
    # `available?(locale)`, and `template(key, locale)`, the raw text of a key in exactly that locale, or nil (no
    # interpolation, no fallbacks: {Localization.find} decides which locale comes next). It may also answer
    # `validation_load_paths`, the YAML files whose `next_station_validations` messages override the gem's (see
    # {Localization.add_validation_load_paths}).
    module GlobalI18n
      module_function

      def locale = ::I18n.locale.to_sym
      def default_locale = ::I18n.default_locale.to_sym
      def available?(locale) = ::I18n.locale_available?(locale)

      def template(key, locale)
        value = ::I18n.t(key, locale: locale, default: nil, fallback: false)
        value if value.is_a?(String)
      end
    end

    # Class level i18n backend of operations and shared error classes. A class reads its parent's until it sets
    # its own.
    module Configurable
      # @param backend [#locale, #default_locale, #available?, #template, nil] See {GlobalI18n}.
      attr_writer :i18n_backend

      # @return [#locale, #default_locale, #available?, #template, nil]
      def i18n_backend
        return @i18n_backend if defined?(@i18n_backend)

        superclass.i18n_backend if superclass.respond_to?(:i18n_backend)
      end
    end
  end
end
