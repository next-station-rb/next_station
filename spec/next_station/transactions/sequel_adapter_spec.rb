# frozen_string_literal: true

require 'spec_helper'

begin
  require 'sequel'
  # sqlite3 is a C extension; on JRuby Sequel reaches SQLite through JDBC.
  require RUBY_ENGINE == 'jruby' ? 'jdbc/sqlite3' : 'sqlite3'
  SEQUEL_AVAILABLE = true
rescue LoadError
  SEQUEL_AVAILABLE = false
end

RSpec.describe NextStation::Transactions::SequelAdapter, if: SEQUEL_AVAILABLE do
  let(:db) { RUBY_ENGINE == 'jruby' ? Sequel.connect('jdbc:sqlite::memory:') : Sequel.sqlite }
  let(:users) { db[:users] }
  let(:sent) { [] }

  # Builds an operation that inserts users and records emails sent from after_commit.
  def operation(adapter = described_class.new(db), &definition)
    table = users
    outbox = sent
    database = db
    Class.new(NextStation::Operation) do
      self.transaction_adapter = adapter
      errors { error_type(:blocked) { message en: 'Blocked' } }
      define_method(:insert) { |state| state.tap { table.insert(email: state.params.fetch(:email)) } }
      define_method(:maybe_block) { |state| state.params[:block] ? error!(type: :blocked) : state }
      define_method(:done) { |state| state.tap { state[:result] = :ok } }
      define_method(:send_email) { |state| outbox << [state.params[:email], database.in_transaction?] }
      class_eval(&definition)
    end
  end

  before { db.create_table(:users) { String :email } }

  after { db.disconnect }

  it 'commits on success and rolls back on a Failure' do
    op = operation { process { transaction { step :insert; step :maybe_block }; step :done } }

    expect(op.new.call({ email: 'a@x.io' })).to be_success
    expect(op.new.call({ email: 'b@x.io', block: true }).error.type).to eq(:blocked)
    expect(users.select_map(:email)).to eq(['a@x.io'])
  end

  it 'raises TransactionError when a step raises Sequel::Rollback' do
    op = operation do
      process { transaction { step :insert; step :rollback }; step :done }
      def rollback(_state) = raise(Sequel::Rollback)
    end

    expect { op.new.call({ email: 'a@x.io' }) }.to raise_error(NextStation::TransactionError)
    expect(users.count).to eq(0)
  end

  it 'rolls back and raises again on an unexpected exception' do
    # Not ArgumentError: Sequel's sqlite adapter takes it for a database error and wraps it.
    boom = Class.new(StandardError)
    op = operation do
      process { transaction { step :insert; step :boom }; step :done }
      define_method(:boom) { |_state| raise boom, 'boom' }
    end

    expect { op.new.call({ email: 'a@x.io' }) }.to raise_error(boom, 'boom')
    expect(users.count).to eq(0)
  end

  it 'uses a savepoint for a nested operation, so its Failure undoes only its own writes' do
    inner = operation { process { transaction { step :insert; step :maybe_block }; step :done } }
    outer = operation do
      process { transaction { step :insert; step :ignore_inner_failure }; step :done }
      define_method(:ignore_inner_failure) { |state| state.tap { inner.new.call({ email: 'in@x.io', block: true }) } }
    end

    expect(outer.new.call({ email: 'out@x.io' })).to be_success
    expect(users.select_map(:email)).to eq(['out@x.io'])
  end

  describe 'after_commit' do
    let(:mailer) do
      operation do
        process { transaction { step :insert }; step :done }
        after_commit :send_email
      end
    end

    it 'runs at once outside a transaction' do
      mailer.new.call({ email: 'a@x.io' })

      expect(sent).to eq([['a@x.io', false]])
    end

    it 'waits for the caller\'s transaction to commit, and is dropped when it rolls back' do
      nested = mailer
      caller_op = operation do
        process { transaction { step :call_mailer; step :maybe_block }; step :done }
        define_method(:call_mailer) { |state| state.tap { nested.new.call({ email: state.params[:email] }) } }
      end

      caller_op.new.call({ email: 'a@x.io' })
      caller_op.new.call({ email: 'b@x.io', block: true })

      expect(sent).to eq([['a@x.io', false]])
      expect(users.select_map(:email)).to eq(['a@x.io'])
    end

    it 'is dropped when the savepoint around it rolls back, even if the outer transaction commits' do
      nested = mailer
      adapter = described_class.new(db)
      outer = operation do
        process { transaction { step :insert; step :nested_then_rollback }; step :done }
        define_method(:nested_then_rollback) do |state|
          db = adapter
          db.transaction do
            nested.new.call({ email: 'in@x.io' })
            raise Sequel::Rollback
          end
          state
        end
      end

      expect(outer.new.call({ email: 'out@x.io' })).to be_success
      expect(sent).to be_empty
      expect(users.select_map(:email)).to eq(['out@x.io'])
    end
  end

  it 'resolves a lambda on every transaction' do
    calls = 0
    database = db
    op = operation(described_class.new(-> { calls += 1; database })) do
      process { transaction { step :insert }; step :done }
    end

    2.times { |n| op.new.call({ email: "#{n}@x.io" }) }

    expect(calls).to eq(2)
  end
end
