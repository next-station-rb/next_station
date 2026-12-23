# frozen_string_literal: true

module NextStation
  # Finds the params a contract drops because it does not declare them. Dropping them is right (a client must not
  # choose what gets saved), but a field someone forgot to add to the contract is lost the same way, without an error.
  # @api private
  module DroppedParams
    # Params that frameworks, forms and clients send along, which a contract leaves out on purpose.
    COMMON = %i[
      _csrf_token authenticity_token _method utf8 commit button
      controller action format
      created_at updated_at
    ].freeze

    module_function

    # @return [Boolean] Whether to look for them: `config.warn_dropped_params`, or only in development and test when
    #   it is nil.
    def warn?
      setting = NextStation.config[:warn_dropped_params]
      setting.nil? ? NextStation.config[:environment].local? : setting
    end

    # Logs a warning, through `publish_log`, when the contract dropped any.
    # @param operation [NextStation::Operation]
    # @param state [NextStation::State] Before its params are replaced.
    # @param kept [Hash] What the contract left of them.
    def report(operation, state, kept)
      dropped = names(state.params, kept)
      return if dropped.empty?

      operation.publish_log(state, :warn, "#{operation.class.name || 'AnonymousOperation'} dropped params not in its " \
                                          "contract: #{dropped.join(', ')}", dropped_params: dropped)
    end

    # @param given [Hash] The params the operation got.
    # @param kept [Hash] What the contract left of them.
    # @return [Array<String>] The names only, never the values: nested ones as `address.zip`. Escaped, because the
    #   client chooses them and they end up in a log.
    def names(given, kept)
      ignored = NextStation.config[:ignored_dropped_params].map(&:to_s)
      (missing(given, kept) - ignored).map { |name| name.inspect[1..-2] }
    end

    def missing(given, kept, prefix = nil)
      kept = kept.transform_keys(&:to_s)
      given.flat_map do |key, value|
        name = "#{prefix}#{key}"
        kept.key?(key.to_s) ? missing_inside(value, kept[key.to_s], "#{name}.") : [name]
      end.uniq
    end

    # The elements of an Array share their names: `items.sku`, whichever item it was in.
    def missing_inside(given, kept, prefix)
      if given.is_a?(Hash) && kept.is_a?(Hash)
        missing(given, kept, prefix)
      elsif given.is_a?(Array) && kept.is_a?(Array)
        given.zip(kept).flat_map { |given_item, kept_item| missing_inside(given_item, kept_item, prefix) }
      else
        []
      end
    end
    private_class_method :missing, :missing_inside
  end
end
