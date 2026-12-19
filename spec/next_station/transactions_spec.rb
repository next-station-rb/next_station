# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/fake_transaction_adapter'

RSpec.describe 'Transactions and after_commit' do
  let(:db) { FakeTransactionAdapter.new }
  let(:effects) { [] }
  let!(:original_adapter) { NextStation.config.transaction_adapter }

  before { NextStation.config.transaction_adapter = db }
  after { NextStation.config.transaction_adapter = original_adapter }

  # Builds an operation whose steps insert rows into the fake database and record effects.
  def operation(&definition)
    database = db
    log = effects
    Class.new(NextStation::Operation) do
      errors do
        error_type(:blocked) { message en: 'Blocked' }
        error_type(:timeout) { message en: 'Timeout' }
      end
      define_method(:db) { database }
      define_method(:effects) { log }
      define_method(:insert_user) { |state| state.tap { db.insert(:user) } }
      define_method(:insert_profile) { |state| state.tap { db.insert(:profile) } }
      define_method(:block) { |_state| error!(type: :blocked) }
      define_method(:done) { |state| state.tap { state[:result] = :ok } }
      define_method(:record_email) { |state| effects << [:email, state[:result]] }
      class_eval(&definition)
    end
  end

  describe 'transaction do ... end' do
    it 'commits the writes when every step succeeds' do
      op = operation { process { transaction { step :insert_user; step :insert_profile }; step :done } }

      expect(op.new.call).to be_success
      expect(db.rows).to eq(%i[user profile])
    end

    it 'rolls back every write of the block on a Failure, and returns that Failure' do
      op = operation { process { transaction { step :insert_user; step :block; step :insert_profile }; step :done } }
      result = op.new.call

      expect(result.error.type).to eq(:blocked)
      expect(db.rows).to be_empty
    end

    it 'keeps the writes made before the block' do
      op = operation { process { step :insert_profile; transaction { step :insert_user; step :block } } }
      op.new.call

      expect(db.rows).to eq(%i[profile])
    end

    it 'rolls back on an unexpected exception and lets it propagate' do
      op = operation do
        process { transaction { step :insert_user; step :boom } }
        def boom(_state) = raise(ArgumentError, 'bug')
      end

      expect { op.new.call }.to raise_error(ArgumentError, 'bug')
      expect(db.rows).to be_empty
    end

    it 'rolls back before converting an exception declared with rescue_from' do
      op = operation do
        rescue_from IOError, as: :timeout
        process { transaction { step :insert_user; step :boom } }
        def boom(_state) = raise(IOError, 'slow')
      end

      expect(op.new.call.error.type).to eq(:timeout)
      expect(db.rows).to be_empty
    end

    it 'raises instead of going on silently when a step rolls back by hand' do
      op = operation do
        process { transaction { step :insert_user; step :manual_rollback; step :insert_profile }; step :done }
        def manual_rollback(_state) = raise(FakeTransactionAdapter::Rollback)
      end

      expect { op.new.call }.to raise_error(NextStation::TransactionError, /ActiveRecord::Rollback.*error!/)
      expect(db.rows).to be_empty
    end

    it 'raises a clear error when no adapter is configured' do
      NextStation.config.transaction_adapter = nil
      op = operation { process { transaction { step :done } } }

      expect { op.new.call }.to raise_error(NextStation::TransactionError, /transaction_adapter is not set/)
    end

    it 'finds steps inside the block, so validation enforcement still works' do
      op = operation do
        validate_with { params { optional(:name).filled(:string) } }
        process { transaction { step :validation; step :done } }
      end

      expect(op.new.call).to be_success
    end

    it 'requires a block' do
      expect { Class.new(NextStation::Operation) { process { transaction } } }.to raise_error(ArgumentError)
    end
  end

  describe 'nested operations' do
    let(:inner) { operation { process { transaction { step :insert_profile; step :maybe_block }; step :done } } }

    before do
      inner.define_method(:maybe_block) { |state| state.params[:block] ? error!(type: :blocked) : state }
    end

    it 'rolls back the outer writes too when the inner Failure reaches the outer operation (call_operation)' do
      child = inner
      outer = operation do
        process { transaction { step :insert_user; step :call_child }; step :done }
        define_method(:call_child) { |state| call_operation(state, child, with_params: { block: true }) }
      end

      expect(outer.new.call.error.type).to eq(:blocked)
      expect(db.rows).to be_empty
    end

    it 'undoes only the inner writes when the caller ignores the inner Failure (savepoint)' do
      child = inner
      outer = operation do
        process { transaction { step :insert_user; step :call_child_ignoring_failure }; step :done }
        define_method(:call_child_ignoring_failure) { |state| state.tap { child.new.call({ block: true }) } }
      end

      expect(outer.new.call).to be_success
      expect(db.rows).to eq(%i[user])
    end
  end

  describe 'after_commit' do
    it 'runs after the commit with the final state' do
      op = operation do
        after_commit :record_email
        process { transaction { step :insert_user }; step :done }
      end
      op.new.call

      expect(effects).to eq([[:email, :ok]])
    end

    it 'never runs after a Failure' do
      op = operation do
        after_commit :record_email
        process { transaction { step :insert_user; step :block } }
      end
      op.new.call

      expect(effects).to be_empty
    end

    it 'runs at once when the operation has no transaction and no adapter is set' do
      NextStation.config.transaction_adapter = nil
      op = operation do
        after_commit :record_email
        process { step :done }
      end
      op.new.call

      expect(effects).to eq([[:email, :ok]])
    end

    it 'waits for the outermost commit when the operation runs nested, and is dropped if the outer one fails' do
      child = operation do
        after_commit :record_email
        process { transaction { step :insert_profile }; step :done }
      end
      outer = operation do
        result_at :effects_inside
        process { transaction { step :call_child; step :check_timing; step :maybe_block } }
        define_method(:call_child) { |state| call_operation(state, child, with_params: {}) }
        define_method(:check_timing) { |state| state.tap { state[:effects_inside] = effects.dup } }
        define_method(:maybe_block) { |state| state.params[:block] ? error!(type: :blocked) : state }
      end

      expect(outer.new.call.value).to eq([]) # not yet sent while the outer transaction was open
      expect(effects).to eq([[:email, :ok]])

      effects.clear
      outer.new.call({ block: true })
      expect(effects).to be_empty
      expect(db.rows).to eq(%i[profile])
    end

    it 'runs inherited callbacks first, in declaration order' do
      parent = operation do
        after_commit :first
        process { step :done }
        def first(_state) = effects << :first
      end
      child = Class.new(parent) do
        after_commit :second
        def second(_state) = effects << :second
      end
      child.new.call

      expect(effects).to eq(%i[first second])
    end

    it 'reports an exception raised by a callback as operation.error, and raises it' do
      published = []
      monitor = Dry::Monitor::Notifications.new(:after_commit_probe)
      %w[operation.start operation.stop step.start step.stop step.retry log.custom].each { |e| monitor.register_event(e) }
      monitor.register_event('operation.error')
      monitor.subscribe('operation.error') { |event| published << event[:error].message }
      original_monitor = NextStation.config.monitor
      NextStation.config.monitor = monitor
      op = operation do
        after_commit :explode
        process { step :done }
        def explode(_state) = raise(ArgumentError, 'callback bug')
      end

      expect { op.new.call }.to raise_error(ArgumentError, 'callback bug')
      expect(published).to eq(['callback bug'])
    ensure
      NextStation.config.monitor = original_monitor
    end

    it 'refuses error! in a callback, since the result is already returned' do
      op = operation do
        after_commit :fail_late
        process { step :done }
        def fail_late(_state) = error!(type: :blocked)
      end

      expect { op.new.call }.to raise_error(NextStation::TransactionError, /error! was called in an after_commit/)
    end

    it 'validates its arguments' do
      expect { Class.new(NextStation::Operation) { after_commit } }.to raise_error(ArgumentError, /at least one/)
      expect { Class.new(NextStation::Operation) { after_commit 'x' } }.to raise_error(ArgumentError, /Symbols/)
    end
  end
end
