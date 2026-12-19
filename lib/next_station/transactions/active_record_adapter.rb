# frozen_string_literal: true

module NextStation
  module Transactions
    # Transaction adapter for ActiveRecord (7.2 or newer for `after_commit`).
    #
    # @example A second database
    #   NextStation.config.transaction_adapter =
    #     NextStation::Transactions::ActiveRecordAdapter.new(-> { AnalyticsRecord })
    class ActiveRecordAdapter
      # @param connection_class [#call, Class, nil] The model class whose connection runs the transaction, or a
      #   lambda returning it (so the Railtie does not load ActiveRecord at boot). Defaults to ActiveRecord::Base.
      def initialize(connection_class = nil)
        @connection_class = connection_class
        freeze
      end

      # `requires_new: true` opens a savepoint when a transaction is already open: a nested operation's Failure
      # rolls back its own writes only, and the caller decides what to do with it.
      def transaction(&block)
        connection_class.transaction(requires_new: true, &block)
      end

      def after_commit(&block)
        unless ::ActiveRecord.respond_to?(:after_all_transactions_commit)
          raise NextStation::TransactionError, 'after_commit needs ActiveRecord 7.2 or newer'
        end

        ::ActiveRecord.after_all_transactions_commit(&block)
      end

      private

      def connection_class
        case @connection_class
        when nil then ::ActiveRecord::Base
        when Proc then @connection_class.call
        else @connection_class
        end
      end
    end
  end
end
