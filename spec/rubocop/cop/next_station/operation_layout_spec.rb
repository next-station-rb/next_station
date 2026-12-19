# frozen_string_literal: true

require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::OperationLayout, :config do
  let(:cop_config) { NextStationCopConfig.for('NextStation/OperationLayout') }

  it 'accepts the macros in the expected order' do
    expect_no_offenses(<<~RUBY)
      class Users::SignUp < ApplicationOperation
        plugin :retry
        depends repository: -> { UserRepository.new }
        validate_with Users::SignUpContract
        errors CommonErrors

        errors do
          error_type :email_taken do
            message en: 'Taken'
          end
        end

        rescue_from ActiveRecord::RecordNotUnique, as: :email_taken

        process do
          step :create_user
        end

        after_commit :enqueue_welcome_email
        result_at :user

        private

        def create_user(state)
          state
        end
      end
    RUBY
  end

  it 'registers one offense on the first misplaced macro and sorts them all with a blank line between groups' do
    expect_offense(<<~RUBY)
      class Users::SignUp < ApplicationOperation
        result_at :user

        process do
        ^^^^^^^ Operation macros are out of order: `process` should come before `result_at`.
          step :create_user
        end

        depends repository: -> { UserRepository.new }
        errors CommonErrors
      end
    RUBY

    expect_correction(<<~RUBY)
      class Users::SignUp < ApplicationOperation
        depends repository: -> { UserRepository.new }

        errors CommonErrors

        process do
          step :create_user
        end

        result_at :user
      end
    RUBY
  end

  it 'moves the comment lines right above a macro with it' do
    expect_offense(<<~RUBY)
      class CreateUser < NextStation::Operation
        # Runs the steps.
        process do
          step :create_user
        end

        # The repository, replaced in tests.
        depends repository: -> { UserRepository.new }
        ^^^^^^^ Operation macros are out of order: `depends` should come before `process`.
      end
    RUBY

    expect_correction(<<~RUBY)
      class CreateUser < NextStation::Operation
        # The repository, replaced in tests.
        depends repository: -> { UserRepository.new }

        # Runs the steps.
        process do
          step :create_user
        end
      end
    RUBY
  end

  it 'keeps the source order of macros in the same group' do
    expect_offense(<<~RUBY)
      class CreateUser < NextStation::Operation
        rescue_from Timeout::Error, as: :timeout
        errors CommonErrors
        ^^^^^^ Operation macros are out of order: `errors` should come before `rescue_from`.
        errors BillingErrors
      end
    RUBY

    expect_correction(<<~RUBY)
      class CreateUser < NextStation::Operation
        errors CommonErrors
        errors BillingErrors

        rescue_from Timeout::Error, as: :timeout
      end
    RUBY
  end

  it 'leaves calls it does not know where they are, swapping the macros around them' do
    expect_offense(<<~RUBY)
      class CreateUser < NextStation::Operation
        include Auditable
        result_at :user
        audit_with :users
        depends clock: -> { Time }
        ^^^^^^^ Operation macros are out of order: `depends` should come before `result_at`.
      end
    RUBY

    expect_correction(<<~RUBY)
      class CreateUser < NextStation::Operation
        include Auditable
        depends clock: -> { Time }
        audit_with :users
        result_at :user
      end
    RUBY
  end

  it 'accepts a leading :: in the superclass' do
    expect_offense(<<~RUBY)
      class CreateUser < ::NextStation::Operation
        result_at :user
        depends clock: -> { Time }
        ^^^^^^^ Operation macros are out of order: `depends` should come before `result_at`.
      end
    RUBY
  end

  it 'ignores classes that do not inherit from a base class' do
    expect_no_offenses(<<~RUBY)
      class Report < Struct
        result_at :user
        depends clock: -> { Time }
      end
    RUBY
  end

  context 'with a custom base class and order' do
    let(:cop_config) do
      NextStationCopConfig.for('NextStation/OperationLayout').merge(
        'BaseClasses' => ['Billing::BaseOperation'],
        'ExpectedOrder' => %w[result dependencies]
      )
    end

    it 'follows the configured order' do
      expect_offense(<<~RUBY)
        class Billing::Charge < Billing::BaseOperation
          depends gateway: -> { Gateway.new }
          result_at :charge
          ^^^^^^^^^ Operation macros are out of order: `result_at` should come before `depends`.
        end
      RUBY
    end
  end
end
