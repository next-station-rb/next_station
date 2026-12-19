# frozen_string_literal: true

require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::PublishLog, :config do
  let(:cop_config) { NextStationCopConfig.for('NextStation/PublishLog') }

  it 'accepts publish_log' do
    expect_no_offenses(<<~RUBY)
      class CreateUser < ApplicationOperation
        def persist(state)
          publish_log(state, :info, 'User persisted', user_id: state[:user].id)
          state
        end
      end
    RUBY
  end

  it 'flags puts, p and warn in a step' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        def persist(state)
          puts state.params.inspect
          ^^^^^^^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, level, message)` instead of `puts`: it reaches the configured logger, tagged with the operation and the step.
          p state
          ^^^^^^^ Use `publish_log(state, level, message)` instead of `p`: it reaches the configured logger, tagged with the operation and the step.
          warn 'slow'
          ^^^^^^^^^^^ Use `publish_log(state, level, message)` instead of `warn`: it reaches the configured logger, tagged with the operation and the step.
          state
        end
      end
    RUBY

    expect_no_corrections
  end

  it 'flags writes to the standard streams' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        def persist(state)
          $stdout.puts 'done'
          ^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, level, message)` instead of `$stdout.puts`: it reaches the configured logger, tagged with the operation and the step.
          STDERR.write 'oops'
          ^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, level, message)` instead of `STDERR.write`: it reaches the configured logger, tagged with the operation and the step.
          state
        end
      end
    RUBY
  end

  it 'flags Rails.logger and logger, and rewrites them with the state argument' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        def persist(st)
          Rails.logger.info("User \#{st[:user].id} persisted")
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, :info, message)` instead of `Rails.logger.info`: it is tagged with the operation and the step, and follows the NextStation logging settings.
          ::Rails.logger.error 'boom'
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, :error, message)` instead of `Rails.logger.error`: it is tagged with the operation and the step, and follows the NextStation logging settings.
          logger.warn('slow')
          ^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, :warn, message)` instead of `logger.warn`: it is tagged with the operation and the step, and follows the NextStation logging settings.
          st
        end
      end
    RUBY

    expect_correction(<<~RUBY)
      class CreateUser < ApplicationOperation
        def persist(st)
          publish_log(st, :info, "User \#{st[:user].id} persisted")
          publish_log(st, :error, 'boom')
          publish_log(st, :warn, 'slow')
          st
        end
      end
    RUBY
  end

  it 'flags a logger call it cannot rewrite, and leaves it' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        def helper
          Rails.logger.info('no state here')
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use `publish_log(state, :info, message)` instead of `Rails.logger.info`: it is tagged with the operation and the step, and follows the NextStation logging settings.
        end

        def persist(state)
          Rails.logger.debug { 'lazy' }
          ^^^^^^^^^^^^^^^^^^ Use `publish_log(state, :debug, message)` instead of `Rails.logger.debug`: it is tagged with the operation and the step, and follows the NextStation logging settings.
          state
        end
      end
    RUBY

    expect_no_corrections
  end

  it 'ignores other loggers, class methods, non operations and nested classes' do
    expect_no_offenses(<<~RUBY)
      class CreateUser < ApplicationOperation
        def persist(state)
          dependency(:audit_log).info('persisted')
          Rails.logger.tagged('x') { state }
          state
        end

        def self.debug!
          puts 'class method'
        end

        class Printer
          def call
            puts 'nested class'
          end
        end
      end

      class Report
        def call
          puts 'not an operation'
        end
      end
    RUBY
  end
end
