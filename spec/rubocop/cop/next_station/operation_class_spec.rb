# frozen_string_literal: true

require_relative '../../../support/rubocop'

# Which classes the cops take for operations, seen through one of them.
RSpec.describe RuboCop::Cop::NextStation::OperationClass do
  let(:cop) do
    name = 'NextStation/PublishLog'
    RuboCop::Cop::NextStation::PublishLog.new(RuboCop::Config.new(name => NextStationCopConfig.for(name)))
  end

  # @return [Boolean] Whether `puts` is flagged in a method of a class with this parent and these macros.
  def checked?(parent, macros = '')
    source = RuboCop::ProcessedSource.new(<<~RUBY, 3.3)
      class Subject#{" < #{parent}" if parent}
        #{macros}
        def persist(state) = puts(state)
      end
    RUBY
    RuboCop::Cop::Commissioner.new([cop], [], raise_error: true).investigate(source).offenses.any?
  end

  it 'finds the base classes in any namespace' do
    %w[NextStation::Operation NextStationOperation Bookshelf::NextStationOperation Admin::Users::NextStationOperation
       ::Bookshelf::NextStationOperation ApplicationOperation Billing::ApplicationOperation].each do |parent|
      expect(checked?(parent)).to be(true), parent
    end
  end

  it 'takes a base class with a namespace as it is' do
    expect(checked?('Other::NextStation::Operation')).to be(false)
    expect(checked?('Bookshelf::Operation')).to be(false)
  end

  it 'finds a subclass of another operation by its own steps' do
    ['process { step :persist }', "process do\n step :a\n step :persist\n end", 'process { parent_steps }',
     'process { transaction { step :persist } }', 'step :persist',
     'branch(->(state) { state[:admin] }) { step :persist }'].each do |macros|
      expect(checked?('CreateUser', macros)).to be(true), macros
    end
  end

  it 'leaves other classes alone' do
    expect(checked?('CreateUser')).to be(false)
    expect(checked?(nil, 'process { step :persist }')).to be(false)
    expect(checked?('Worker', 'process { run }')).to be(false)
    expect(checked?('Worker', 'step "one"')).to be(false)
    expect(checked?('Trailblazer::Operation', 'step :persist')).to be(false)
  end
end
