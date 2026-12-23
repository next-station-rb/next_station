# frozen_string_literal: true

require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::DryOperationParent, :config do
  it 'flags the base operation of the app and of a slice' do
    expect_offense(<<~RUBY)
      module Bookshelf
        class CreateUser < Bookshelf::Operation
                           ^^^^^^^^^^^^^^^^^^^^ `Bookshelf::Operation` belongs to dry-operation: inherit from `Bookshelf::NextStationOperation` and list the steps in `process`.
        end

        class DeleteUser < Operation
                           ^^^^^^^^^ `Operation` belongs to dry-operation: inherit from `NextStationOperation` and list the steps in `process`.
        end
      end
    RUBY
  end

  it 'flags Dry::Operation' do
    expect_offense(<<~RUBY)
      class CreateUser < ::Dry::Operation
                         ^^^^^^^^^^^^^^^^ `Dry::Operation` belongs to dry-operation: inherit from `NextStationOperation` and list the steps in `process`.
      end
    RUBY
  end

  it 'accepts the base classes themselves and the operations of NextStation' do
    expect_no_offenses(<<~RUBY)
      module Bookshelf
        class Operation < Dry::Operation
        end

        class NextStationOperation < NextStation::Operation
        end

        class CreateUser < Bookshelf::NextStationOperation
        end

        class CreateAdmin < CreateUser
        end

        class Plain
        end
      end
    RUBY
  end

  it 'is off by default, and limited to the app and its slices' do
    config = NextStationCopConfig.for('NextStation/DryOperationParent')

    expect(config).to include('Enabled' => false, 'Include' => ['**/app/**/*.rb', '**/slices/**/*.rb'])
  end
end
