# frozen_string_literal: true

# An in-memory stand-in for a database with savepoints, following the adapter contract in
# NextStation::Transactions: nested transactions are isolated, an exception rolls back the innermost level and is
# raised again, `Rollback` is swallowed like ActiveRecord::Rollback, and after_commit waits for the outermost commit.
class FakeTransactionAdapter
  class Rollback < StandardError; end

  attr_reader :rows

  def initialize
    @rows = []
    @depth = 0
    @pending = []
  end

  def insert(row) = @rows << row

  def transaction
    snapshot = @rows.dup
    pending_before = @pending.size
    @depth += 1
    yield
  rescue Rollback
    restore(snapshot, pending_before)
    nil
  rescue Exception # rubocop:disable Lint/RescueException -- like ActiveRecord, a Halt rolls back too
    restore(snapshot, pending_before)
    raise
  ensure
    @depth -= 1
    flush if @depth.zero?
  end

  def after_commit(&block)
    @depth.zero? ? block.call : @pending << block
  end

  private

  def restore(snapshot, pending_before)
    @rows.replace(snapshot)
    @pending.slice!(pending_before..)
  end

  def flush
    callbacks = @pending.dup
    @pending.clear
    callbacks.each(&:call)
  end
end
