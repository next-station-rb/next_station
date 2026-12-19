# frozen_string_literal: true

module NextStation
  module Transactions
    # Transaction adapter for Sequel, and for ROM SQL and Hanami DB, which run on it.
    #
    # @example Plain Sequel
    #   NextStation.config.transaction_adapter = NextStation::Transactions::SequelAdapter.new(DB)
    # @example An operation on another database
    #   class Reports::Rebuild < ApplicationOperation
    #     self.transaction_adapter = NextStation::Transactions::SequelAdapter.new(-> { REPORTS_DB })
    #   end
    class SequelAdapter
      # @param database [Sequel::Database, Proc] The database, or a lambda returning it (resolved on every
      #   transaction, so it can be built after the operation class is loaded). A lambda may return nil when
      #   there is no database: `transaction` raises then, and `after_commit` runs its block at once.
      def initialize(database)
        @database = database
        freeze
      end

      # `savepoint: true` opens a savepoint when a transaction is already open: a nested operation's Failure
      # rolls back its own writes only, and the caller decides what to do with it.
      # @raise [NextStation::TransactionError] When the lambda gives no database.
      def transaction(&block)
        db = database || raise(NextStation::TransactionError, 'There is no database to open a transaction on')
        db.transaction(savepoint: true, &block)
      end

      # `savepoint: true` ties the callback to the innermost savepoint, so it is dropped if that savepoint rolls
      # back, even when the outer transaction commits. Outside a transaction Sequel runs it at once.
      def after_commit(&block)
        db = database
        db ? db.after_commit(savepoint: true, &block) : yield
      end

      private

      def database
        # Not `respond_to?(:call)`: Sequel::Database#call runs a prepared statement.
        @database.is_a?(Proc) ? @database.call : @database
      end
    end
  end
end
