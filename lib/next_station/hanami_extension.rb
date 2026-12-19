# frozen_string_literal: true

require 'dry-configurable'
require_relative 'transactions/sequel_adapter'

module NextStation
  # Hanami 3 integration, loaded by `require 'next_station'` when Hanami is loaded first (`config/app.rb`), or with
  # `require 'next_station/hanami_extension'`.
  #
  # Like Hanami does with its own operations, actions and views, each operation (and each NextStation::Errors
  # class) defined in the namespace of a slice is configured for that slice when it is first subclassed there:
  #
  # - its i18n backend is the slice's `"i18n"` component (when the i18n gem is bundled): the slice's current locale
  #   is the locale of a call that gives none, and error messages can live under `next_station.errors` in the
  #   slice's `config/i18n` (`config.i18n`);
  # - its `transaction` blocks and `after_commit` callbacks run on the slice's `"db.gateway"` (when hanami-db is
  #   bundled), through {Transactions::SequelAdapter} (`config.transactions`).
  #
  # The first operation also configures what is global to the app, unless `NextStation.configure` already set it:
  # the environment comes from `Hanami.env`, and NextStation logs through the app's `"logger"` with structured
  # logging (`config.logger`), so Hanami formats and filters the fields.
  #
  # Set the options before the operations load, in `config/app.rb`:
  #
  # @example
  #   require "hanami"
  #   require "next_station"
  #
  #   NextStation::HanamiExtension.config.transactions = false # set transaction_adapter yourself
  module HanamiExtension
    extend Dry::Configurable

    setting :logger, default: true
    setting :i18n, default: true
    setting :transactions, default: true

    # A slice's `"i18n"` component as a NextStation i18n backend (see NextStation::Localization::GlobalI18n). The
    # component is resolved on every call, so it is never started before it is needed.
    class SliceI18n
      # @param slice [Hanami::Slice]
      def initialize(slice)
        @slice = slice
        freeze
      end

      def locale = component.locale
      def default_locale = component.default_locale
      def available?(locale) = component.available_locales.include?(locale.to_sym)

      # `exists?` first, so the component's fallbacks never answer for another locale; `skip_interpolation`, so
      # the template comes back with its `%{...}` for NextStation to fill.
      def template(key, locale)
        return unless component.exists?(key, locale: locale)

        value = component.translate(key, locale: locale, skip_interpolation: true)
        value if value.is_a?(String)
      end

      private

      def component = @slice['i18n']
    end

    # Configures the operations and error classes defined in a slice (see {HanamiExtension.configure_class}).
    module InheritedHook
      # @api private
      def inherited(subclass)
        super
        HanamiExtension.configure_class(subclass)
      end
    end

    @app_mutex = Mutex.new
    @configured_apps = []

    class << self
      # Configures a class defined in a slice's namespace. A subclass defined in the same slice as its parent
      # inherits the parent's configuration instead.
      # @param klass [Class] A NextStation::Operation or NextStation::Errors subclass.
      # @return [void]
      def configure_class(klass)
        slice = slice_for(klass)
        return if slice.nil? || slice.equal?(slice_for(klass.superclass))

        configure_app(slice.app)
        klass.i18n_backend = SliceI18n.new(slice) if config.i18n && ::Hanami.bundled?('i18n')
        configure_transactions(klass, slice) if klass.respond_to?(:transaction_adapter=)
      end

      # @param klass [Class]
      # @return [Hanami::Slice, nil] The slice whose namespace holds the class (the app included), as Hanami
      #   finds it for its own components.
      def slice_for(klass)
        name = klass.name
        return unless name && ::Hanami.app?

        ::Hanami.app.with_slices.detect { |slice| name.start_with?("#{slice.namespace}::") }
      end

      private

      # Once per app: the environment and the logger, unless the app already configured them.
      def configure_app(app)
        @app_mutex.synchronize do
          next if @configured_apps.include?(app)

          settings = NextStation.config
          settings.environment = ::Hanami.env.to_s unless settings.configured?(:environment)
          configure_logger(settings, app) if config.logger && !settings.configured?(:logger)
          @configured_apps << app
        end
      end

      def configure_logger(settings, app)
        settings.logger = app['logger']
        settings.structured_logging = true unless settings.configured?(:structured_logging)
      end

      def configure_transactions(operation_class, slice)
        return unless config.transactions && ::Hanami.bundled?('hanami-db')

        operation_class.transaction_adapter = Transactions::SequelAdapter.new(-> { database_of(slice) })
      end

      # The Sequel database under the slice's default gateway, or nil when the slice has no database.
      def database_of(slice)
        slice['db.gateway'].connection if slice.key?('db.gateway')
      end
    end
  end
end

NextStation::Operation.singleton_class.prepend(NextStation::HanamiExtension::InheritedHook)
NextStation::Errors.singleton_class.prepend(NextStation::HanamiExtension::InheritedHook)
