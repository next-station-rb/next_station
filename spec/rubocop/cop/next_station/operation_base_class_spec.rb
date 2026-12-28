# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../support/rubocop'

RSpec.describe RuboCop::Cop::NextStation::OperationBaseClass, :config do
  let(:ruby_version) { 3.3 }

  # Enabled, and without Include: the files of these examples are outside the directory RuboCop runs in.
  let(:cop_config) { NextStationCopConfig.for('NextStation/OperationBaseClass').except('Include').merge('Enabled' => true) }
  let(:root) { Dir.mktmpdir }
  let(:path) { "#{root}/app/operations/create_user.rb" }

  after { FileUtils.rm_rf(root) }

  def base_file(relative, namespace, name = 'NextStationOperation')
    FileUtils.mkdir_p(File.dirname("#{root}/#{relative}"))
    File.write("#{root}/#{relative}", "module #{namespace}\n  class #{name} < NextStation::Operation\n  end\nend\n")
  end

  it 'corrects dry-operation and the Operation classes to the base of the app' do
    base_file('app/next_station_operation.rb', 'Bookshelf')

    %w[Dry::Operation Application::Operation NextStation::Operation].each do |parent|
      expect_offense(<<~RUBY, path, parent: parent)
        class CreateUser < %{parent}
                           ^{parent} `CreateUser` must inherit from the base operation (NextStationOperation or ApplicationOperation).
        end
      RUBY
      expect_correction("class CreateUser < Bookshelf::NextStationOperation\nend\n")
    end
  end

  it 'prefers the base of the slice' do
    base_file('app/next_station_operation.rb', 'Bookshelf')
    base_file('slices/admin/next_station_operation.rb', 'Admin')

    expect_offense(<<~RUBY, "#{root}/slices/admin/operations/ban_user.rb")
      class BanUser < Dry::Operation
                      ^^^^^^^^^^^^^^ `BanUser` must inherit from the base operation (NextStationOperation or ApplicationOperation).
      end
    RUBY
    expect_correction("class BanUser < Admin::NextStationOperation\nend\n")
  end

  it 'does not correct without a base file' do
    expect_offense(<<~RUBY, path)
      class CreateUser < Dry::Operation
                         ^^^^^^^^^^^^^^ `CreateUser` must inherit from the base operation (NextStationOperation or ApplicationOperation).
      end
    RUBY
    expect_no_corrections
  end

  it 'flags a class with no parent that acts as an operation' do
    expect_offense(<<~RUBY, path)
      class CreateUser
            ^^^^^^^^^^ `CreateUser` must inherit from the base operation (NextStationOperation or ApplicationOperation).
        def call(params) = params
      end
    RUBY
    expect_no_corrections
  end

  it 'accepts the bases, their subclasses, subclasses of operations and other classes' do
    expect_no_offenses(<<~RUBY, path)
      class ApplicationOperation < NextStation::Operation; end
      class CreateUser < Bookshelf::NextStationOperation; end
      class CreateAdmin < CreateUser
        process { parent_steps }
      end
      class Failed < StandardError; end
      class Value; end
    RUBY
  end

  it 'is off by default, and limited to the operation directories' do
    expect(NextStationCopConfig.for('NextStation/OperationBaseClass'))
      .to include('Enabled' => false, 'Include' => ['**/app/operations/**/*.rb', '**/slices/*/operations/**/*.rb'])
  end
end
