# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::HardcodedDependency do
  let(:name) { 'NextStation/HardcodedDependency' }
  let(:settings) { {} }
  let(:root) { Dir.pwd }
  let(:cop) do
    options = NextStationCopConfig.for(name).merge(settings)
    described_class.new(RuboCop::Config.new({ name => options }, File.join(root, '.rubocop.yml')))
  end

  # @return [Array<String>] The messages for a statement in a step of an operation.
  def messages(statement, macros: '', method: 'persist(state)', parent: 'ApplicationOperation')
    source = RuboCop::ProcessedSource.new(<<~RUBY, 3.3)
      class CreateUser < #{parent}
        #{macros}
        def #{method}
          #{statement}
        end
      end
    RUBY
    RuboCop::Cop::Commissioner.new([cop], [], raise_error: true).investigate(source).offenses.map(&:message)
  end

  it 'flags the objects and operations a step uses by name' do
    ['Mailer.new.welcome(1)', '::Mailer.new', 'client = Stripe::Client.new(key: 1)', 'Users::FindUser.call({ id: 1 })',
     'Users::FindUser.new.call({ id: 1 })', 'state[:a].each { |id| Mailer.new.welcome(id) }',
     'Net::HTTP.new("example.com")'].each do |statement|
      expect(messages(statement).size).to eq(1), statement
    end
  end

  it 'tells how to declare them' do
    expect(messages('Mailer.new')).to eq(
      ['Declare `Mailer` with `depends`, or with `Deps` if it is a Hanami component, instead of using it by name in ' \
       'the operation, so that a spec can replace it.']
    )
  end

  it 'flags the components read from a container' do
    %w[Hanami.app Bookshelf::App Admin::Slice].each do |container|
      expect(messages(%(#{container}["repos.user_repo"].create({}))))
        .to eq(['Take the component with `include Deps["repos.user_repo"]` instead of reading it from ' \
                "`#{container}`, so that a spec can replace it."])
    end
  end

  it 'accepts dependencies that were declared' do
    macros = 'depends mailer: -> { Mailer.new }, repo: UserRepo.new'

    expect(messages('dependency(:mailer).welcome(user_repo.create(state.params))', macros: macros)).to be_empty
    expect(messages('super(**deps)', method: 'initialize(mailer: Mailer.new, **deps)')).to be_empty
  end

  it 'accepts values, errors and the class methods of any constant' do
    ['Set.new([1])', 'Time.new(2026)', 'StringIO.new', 'Bookshelf::Results::Todo.new(id: 1).to_h',
     'raise Stripe::Declined.new("no")', 'PaymentError.new("no")', 'User.find(1)', 'Mailer.welcome(1)',
     'NextStation::Types::Email["a@b.c"]', 'SETTINGS["url"]', 'state[:builder].new', 'ENV["TOKEN"]'].each do |statement|
      expect(messages(statement)).to be_empty, statement
    end
  end

  it 'accepts what the operation itself defines' do
    expect(messages('Line.new(1)', macros: 'Line = Struct.new(:price)')).to be_empty
    expect(messages('Line.new', macros: 'class Line; end')).to be_empty
  end

  it 'checks only the instance methods of operations' do
    expect(messages('Mailer.new', parent: 'ApplicationService')).to be_empty
    expect(messages('Mailer.new', method: 'self.build')).to be_empty
  end

  context 'with AllowedClasses' do
    let(:settings) { { 'AllowedClasses' => ['Money'] } }

    it 'accepts them, in any namespace' do
      expect(messages('[Money.new(1), ::Money.new(1), Billing::Money.new(1), Money::Bank.new]')).to be_empty
      expect(messages('MoneyGateway.new').size).to eq(1)
      expect(messages('Set.new')).to be_empty
    end
  end

  context 'with ForbiddenReceivers' do
    let(:settings) { { 'ForbiddenReceivers' => ['Stripe'] } }

    it 'flags any method of theirs' do
      expect(messages('Stripe::Charge.create(amount: 1)').size).to eq(1)
      expect(messages('User.create!(name: "Ana")')).to be_empty
      expect(messages('raise Stripe::Declined.new("no")')).to be_empty
    end
  end

  context 'with models in the app' do
    around do |example|
      Dir.mktmpdir do |dir|
        @root = dir
        FileUtils.mkdir_p(File.join(dir, 'app/models/api'))
        %w[user api/access_token].each { |path| File.write(File.join(dir, "app/models/#{path}.rb"), '') }
        example.run
      end
    end

    let(:root) { @root }

    it 'accepts building one' do
      expect(messages('[User.new, ::User.new, API::AccessToken.new, AccessToken.new]')).to be_empty
      expect(messages('UserMailer.new').size).to eq(1)
    end

    it 'gives the cache of RuboCop a checksum of them' do
      other = described_class.new(RuboCop::Config.new({ name => { 'ModelDirectories' => [] } }, ''))

      expect(cop.external_dependency_checksum).not_to eq(other.external_dependency_checksum)
    end
  end
end
