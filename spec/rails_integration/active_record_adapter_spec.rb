# frozen_string_literal: true

require 'spec_helper'

begin
  require 'active_record'
  # sqlite3 is a C extension; on JRuby the JDBC adapter provides the 'sqlite3' adapter.
  require RUBY_ENGINE == 'jruby' ? 'activerecord-jdbcsqlite3-adapter' : 'sqlite3'
  require 'next_station/transactions/active_record_adapter'
  ACTIVE_RECORD_AVAILABLE = true
rescue LoadError
  ACTIVE_RECORD_AVAILABLE = false
end

RSpec.describe 'NextStation::Transactions::ActiveRecordAdapter', if: ACTIVE_RECORD_AVAILABLE do
  let(:sent) { [] }
  let!(:original_adapter) { NextStation.config.transaction_adapter }
  let(:user_class) do
    Class.new(ActiveRecord::Base) do
      self.table_name = 'users'
      def self.name = 'User'
    end
  end

  # Builds an operation that inserts users and records emails sent from after_commit.
  def operation(&definition)
    model = user_class
    outbox = sent
    Class.new(NextStation::Operation) do
      errors { error_type(:blocked) { message en: 'Blocked' } }
      define_method(:users) { model }
      define_method(:outbox) { outbox }
      define_method(:insert) { |state| state.tap { users.create!(email: state.params.fetch(:email)) } }
      define_method(:maybe_block) { |state| state.params[:block] ? error!(type: :blocked) : state }
      define_method(:done) { |state| state.tap { state[:result] = :ok } }
      define_method(:send_email) { |state| outbox << [state.params[:email], users.connection.transaction_open?] }
      class_eval(&definition)
    end
  end

  before do
    ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
    ActiveRecord::Base.connection.create_table(:users, force: true) { |table| table.string :email }
    NextStation.config.transaction_adapter = NextStation::Transactions::ActiveRecordAdapter.new
  end

  after { NextStation.config.transaction_adapter = original_adapter }

  it 'commits on success and rolls back on a Failure' do
    op = operation { process { transaction { step :insert; step :maybe_block }; step :done } }

    expect(op.new.call({ email: 'a@x.io' })).to be_success
    expect(op.new.call({ email: 'b@x.io', block: true }).error.type).to eq(:blocked)
    expect(user_class.pluck(:email)).to eq(['a@x.io'])
  end

  it 'raises TransactionError when a step raises ActiveRecord::Rollback' do
    op = operation do
      process { transaction { step :insert; step :rollback }; step :done }
      def rollback(_state) = raise(ActiveRecord::Rollback)
    end

    expect { op.new.call({ email: 'a@x.io' }) }.to raise_error(NextStation::TransactionError)
    expect(user_class.count).to eq(0)
  end

  it 'uses a savepoint for a nested operation, so its Failure undoes only its own writes' do
    inner = operation { process { transaction { step :insert; step :maybe_block }; step :done } }
    outer = operation do
      process { transaction { step :insert; step :ignore_inner_failure }; step :done }
      define_method(:ignore_inner_failure) { |state| state.tap { inner.new.call({ email: 'in@x.io', block: true }) } }
    end

    expect(outer.new.call({ email: 'out@x.io' })).to be_success
    expect(user_class.pluck(:email)).to eq(['out@x.io'])
  end

  context 'with after_commit', if: ACTIVE_RECORD_AVAILABLE && ActiveRecord.respond_to?(:after_all_transactions_commit) do
    it 'runs once the caller\'s transaction commits, and not when it rolls back' do
      op = operation do
        after_commit :send_email
        process { transaction { step :insert }; step :done }
      end

      ActiveRecord::Base.transaction do
        op.new.call({ email: 'kept@x.io' })
        expect(sent).to be_empty
      end
      ActiveRecord::Base.transaction do
        op.new.call({ email: 'dropped@x.io' })
        raise ActiveRecord::Rollback
      end

      expect(sent).to eq([['kept@x.io', false]])
    end
  end
end
