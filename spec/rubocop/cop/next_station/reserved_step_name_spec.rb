# frozen_string_literal: true

require_relative '../../../support/rubocop'
require 'next_station/generators'

RSpec.describe RuboCop::Cop::NextStation::ReservedStepName, :config do
  let(:ruby_version) { 3.3 }

  let(:cop_config) { NextStationCopConfig.for('NextStation/ReservedStepName') }

  def operation(body)
    "class CreateUser < ApplicationOperation\n#{body}\nend\n"
  end

  it 'flags the names of methods of NextStation::Operation, wherever the step is declared' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        process do
          step :call
               ^^^^^ `call` is a method of NextStation::Operation: pick another step name.
          branch ->(state) { state[:admin] } do
            step :publish_log, attempts: 2
                 ^^^^^^^^^^^^ `publish_log` is a method of NextStation::Operation: pick another step name.
          end
          transaction do
            step :format
                 ^^^^^^^ `format` is a method of NextStation::Operation: pick another step name.
          end
        end
      end
    RUBY
  end

  it 'flags exactly the names the gem reserves' do
    names = NextStation::Operation.instance_methods + NextStation::Operation.private_instance_methods
    names = (names - [:validation]).grep(/\A[a-z_]+[?!]?\z/) + %i[persist notify]
    steps = names.map { |name| "  step :#{name}" }.join("\n")
    source = RuboCop::ProcessedSource.new(operation(steps), 3.3)
    flagged = RuboCop::Cop::Commissioner.new([cop], [], raise_error: true).investigate(source).offenses
                                        .map { |offense| offense.location.source.delete_prefix(':').to_sym }

    expect(flagged).to match_array(names.select { |name| NextStation::Generators.reserved?(name) })
  end

  it 'accepts the built-in validation step, also when a method wraps it' do
    expect_no_offenses(operation(<<~RUBY))
      process do
        step :validation
      end

      def validation(state)
        super
      end
    RUBY
    expect_no_offenses(operation('step :validation'))
  end

  it 'flags a validation method that replaces the built-in step' do
    expect_offense(<<~RUBY)
      class CreateUser < ApplicationOperation
        process do
          step :validation
               ^^^^^^^^^^^ `validation` is the built-in step that runs the contract, and `def validation` replaces it: pick another step name.
        end

        def validation(state)
          state
        end
      end
    RUBY
  end

  it 'leaves other classes alone' do
    expect_no_offenses("class Stairs\n  step :call\nend\n")
  end
end
