# frozen_string_literal: true

require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::RedefinedOperationMacro, :config do
  let(:cop_config) { NextStationCopConfig.for('NextStation/RedefinedOperationMacro') }

  it 'accepts each macro declared once' do
    expect_no_offenses(<<~RUBY)
      class CreateUser < ApplicationOperation
        depends repository: -> { UserRepository.new }
        depends clock: -> { Time }
        errors CommonErrors
        errors BillingErrors

        process do
          step :create_user
        end

        result_at :user
      end
    RUBY
  end

  it 'flags a second process block' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        process do
          step :create_user
        end

        process do
        ^^^^^^^ `process` is already declared on line 2; this call replaces it.
          step :send_welcome_email
        end
      end
    RUBY
  end

  it 'flags a second validate_with and result_at' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        validate_with SignUpContract
        validate_with StrictSignUpContract
        ^^^^^^^^^^^^^ `validate_with` is already declared on line 2; this call replaces it.
        result_at :user
        result_at :account
        ^^^^^^^^^ `result_at` is already declared on line 4; this call replaces it.
      end
    RUBY
  end

  it 'flags class level steps next to a process block' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        step :normalize_email
        ^^^^ Declare `step` inside the `process` block; a class level `step` next to `process` is easy to lose.

        process do
          step :create_user
        end
      end
    RUBY
  end

  it 'accepts class level steps without a process block' do
    expect_no_offenses(<<~RUBY)
      class CreateUser < ApplicationOperation
        step :normalize_email
        step :create_user
      end
    RUBY
  end

  it 'ignores classes that neither inherit from a base class nor declare steps' do
    expect_no_offenses(<<~RUBY)
      class Pipeline < Base
        process { run :a }
        process { run :b }
      end
    RUBY
  end
end
