# frozen_string_literal: true

require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::UndefinedStep, :config do
  let(:ruby_version) { 3.3 }

  let(:cop_config) { NextStationCopConfig.for('NextStation/UndefinedStep').merge('AllowedSteps' => ['authorize']) }

  it 'flags a step without its method' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        process do
          step :validation
          step :authorize
          step :persist
               ^^^^^^^^ `step :persist` has no `def persist` in this class.
        end
      end
    RUBY
  end

  it 'flags a private step no one runs' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        process do
          step :persist
        end

        private

        def persist(state)
          state
        end

        def notify(state)
            ^^^^^^ `notify` looks like a step, but no `step :notify` runs it.
          state
        end
      end
    RUBY
  end

  it 'flags the private forms of a method too' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        step :persist

        def persist(state) = state

        private def audit(state) = state
                    ^^^^^ `audit` looks like a step, but no `step :audit` runs it.

        def notify(state) = state
            ^^^^^^ `notify` looks like a step, but no `step :notify` runs it.
        private :notify
      end
    RUBY
  end

  it 'accepts private methods that are used, or are not steps' do
    expect_no_offenses(<<~RUBY)
      class CreateUser < ApplicationOperation
        after_commit :notify

        process do
          step :persist
        end

        def persist(state)
          tag(state)
          call_operation(state, Other, on_failure: :recover)
        end

        private

        def tag(state)
          state
        end

        def notify(state) = state
        def recover(state, error) = state
        def recovered(state) = state[:user]
        def normalize(email) = email.downcase
      end
    RUBY
  end

  it 'counts attributes, aliases and define_method as methods' do
    expect_no_offenses(<<~RUBY)
      class CreateUser < ApplicationOperation
        include Deps["repos.user_repo"]

        process do
          step :persist
          step :store
          step :notify
        end

        define_method(:persist) { |state| state }
        alias_method :store, :persist
        alias notify persist
      end
    RUBY
  end

  it 'skips classes that may get methods from elsewhere' do
    ['include Notifications', 'plugin :audit', 'define_method(name) { |state| state }', 'step step_name',
     'def method_missing(name, *args) = super'].each do |line|
      expect_no_offenses("class CreateUser < ApplicationOperation\n  #{line}\n  step :persist\nend\n")
    end
    expect_no_offenses("class CreateAdmin < CreateUser\n  step :persist\nend\n")
  end
end
