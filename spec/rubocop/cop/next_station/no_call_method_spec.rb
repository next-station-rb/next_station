# frozen_string_literal: true

require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::NoCallMethod, :config do
  let(:ruby_version) { 3.3 }

  let(:cop_config) { NextStationCopConfig.for('NextStation/NoCallMethod') }

  it 'flags call in an operation' do
    expect_offense(<<~RUBY)
      class CreateUser < Bookshelf::NextStationOperation
        def call(params)
            ^^^^ Do not define `call` in an operation: declare the steps in `process do ... end`.
          params
        end
      end
    RUBY
  end

  it 'accepts a call that wraps the original, a class method and other classes' do
    expect_no_offenses(<<~RUBY)
      class ApplicationOperation < NextStation::Operation
        def call(params = {}, context = {})
          super
        end

        def self.call(params) = new.call(params)
      end

      class Worker < Base
        def call = nil
      end
    RUBY
  end
end
