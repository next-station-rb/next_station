# frozen_string_literal: true

module NextStation
  # Runs `transaction do ... end` blocks and `after_commit` callbacks through the configured
  # `config.transaction_adapter`. The core knows no database: an adapter only needs two methods.
  #
  # - `transaction { ... }`: runs the block in a transaction. Nested calls must be isolated (a savepoint), so a
  #   nested operation's Failure undoes its own writes whatever its caller does. Any exception leaving the block
  #   rolls it back and is raised again, including those that are not a StandardError: a `Failure` leaves the
  #   block as one (`error!` raises an `Operation::Halt`), which is how it triggers the rollback.
  # - `after_commit { ... }`: runs the block once the outermost transaction commits; at once when none is open;
  #   never if it rolls back.
  #
  # The adapter is the operation's own (`self.transaction_adapter = ...` in the class), else
  # `config.transaction_adapter`. With Rails, the Railtie sets {Transactions::ActiveRecordAdapter}; with Hanami,
  # each operation gets a {Transactions::SequelAdapter} on the database of its slice.
  # @api private
  module Transactions
    autoload :SequelAdapter, File.expand_path('transactions/sequel_adapter', __dir__)

    module_function

    # @param operation_class [Class]
    # @yieldreturn [NextStation::State]
    # @return [NextStation::State]
    # @raise [TransactionError] With no adapter, or when the adapter swallowed a rollback.
    def wrap(operation_class)
      completed = false
      state = adapter!(operation_class).transaction do
        result = yield
        completed = true
        result
      end
      return state if completed

      # The block stopped early without an exception reaching us: something rolled it back and the adapter
      # swallowed it (`raise ActiveRecord::Rollback` in a step). Going on would skip the remaining steps silently.
      raise TransactionError, 'The transaction was rolled back without a Failure (did a step raise ' \
                              'ActiveRecord::Rollback?). Use error! to stop the operation instead.'
    end

    # @return [#transaction, #after_commit]
    # @raise [TransactionError] When no adapter is configured.
    def adapter!(operation_class)
      operation_class.transaction_adapter ||
        raise(TransactionError, "#{operation_class.name || 'An operation'} uses `transaction`, but " \
                                'NextStation.config.transaction_adapter is not set')
    end

    # Runs the operation's `after_commit` callbacks once its writes are committed, or at once outside a
    # transaction (or without an adapter).
    # @param operation [NextStation::Operation]
    # @param state [NextStation::State] The final state, passed to each callback.
    # @return [void]
    def after_commit(operation, state)
      names = operation.class.definition.after_commit_callbacks
      return if names.empty?

      run = lambda do
        names.each { |name| operation.send(name, state) }
      rescue Operation::Halt
        raise TransactionError, "error! was called in an after_commit callback of #{operation.class.name || 'an ' \
                                'operation'}: the result is already returned, so it cannot become a Failure"
      end
      adapter = operation.class.transaction_adapter
      adapter ? adapter.after_commit(&run) : run.call
    end
  end
end
