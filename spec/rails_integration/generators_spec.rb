# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe 'NextStation generators' do
  let(:root) { Dir.mktmpdir }

  before do
    skip 'railties is not installed' if Gem::Specification.find_all_by_name('railties').empty?
  end

  after { FileUtils.remove_entry(root) }

  def generate(*args)
    script = File.expand_path('run_generators.rb', __dir__)
    lib = File.expand_path('../../lib', __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, '-I', lib, script, root, *args)
    [output, status]
  end

  def generate!(*args)
    output, status = generate(*args)
    raise "Generator failed:\n#{output}" unless status.success? && !output.match?(/Error|Unknown|clash/)

    output
  end

  def read(path) = File.read(File.join(root, path))
  def exist?(path) = File.exist?(File.join(root, path))

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.write(File.join(root, path), content)
  end

  def call_generated(constant, params)
    JSON.parse(generate!('call', constant, JSON.generate(params)).lines.last, symbolize_names: true)
  end

  # RuboCop with its defaults and the NextStation cops, on the generated files.
  def rubocop_offenses(*paths)
    write('.rubocop-spec.yml', <<~YAML)
      plugins:
        - next_station:
            require_path: rubocop/next_station
      AllCops:
        NewCops: disable
        SuggestExtensions: false
    YAML
    write('Gemfile', "source 'https://rubygems.org'\n") # RuboCop finds the project root by its Gemfile
    # In its own process and from the app's root, as in an app: RuboCop memoizes the project root, and its default
    # excludes (test/**, spec/**) are relative to it.
    output, = Open3.capture2e(RbConfig.ruby, Gem.bin_path('rubocop', 'rubocop'), '--config', '.rubocop-spec.yml',
                              '--format', 'emacs', '--cache', 'false', *paths, chdir: root)
    output.lines.grep(/: [CWEF]: /)
  end

  describe 'next_station:install' do
    it 'creates the base operation and the initializer' do
      generate!('install')

      expect(read('app/operations/application_operation.rb'))
        .to include('class ApplicationOperation < NextStation::Operation')
      expect(read('config/initializers/next_station.rb')).to include('NextStation.configure do |config|')
      expect(rubocop_offenses('app/operations/application_operation.rb', 'config/initializers/next_station.rb'))
        .to be_empty
    end

    it 'adds the cops to .rubocop.yml, once' do
      write('.rubocop.yml', "inherit_gem:\n  rubocop-rails-omakase: rubocop.yml\n")
      generate!('install')
      generate!('install')

      expect(read('.rubocop.yml')).to eq(<<~YAML)
        inherit_gem:
          rubocop-rails-omakase: rubocop.yml

        plugins:
          - next_station:
              require_path: rubocop/next_station
      YAML
    end

    it 'adds the cops to an existing plugins list' do
      write('.rubocop.yml', "plugins:\n  - rubocop-rails\n\nAllCops:\n  NewCops: enable\n")
      generate!('install')

      expect(read('.rubocop.yml')).to eq(<<~YAML)
        plugins:
          - next_station:
              require_path: rubocop/next_station
          - rubocop-rails

        AllCops:
          NewCops: enable
      YAML
    end

    it 'requires the RSpec helpers in spec/rails_helper.rb, after rspec/rails, once' do
      helper = "require 'spec_helper'\nrequire_relative '../config/environment'\nrequire 'rspec/rails'\n\n" \
               "RSpec.configure { |config| config.use_transactional_fixtures = true }\n"
      write('spec/rails_helper.rb', helper)
      generate!('install')
      generate!('install', '--force')

      expect(read('spec/rails_helper.rb'))
        .to eq(helper.sub("require 'rspec/rails'\n", "require 'rspec/rails'\nrequire 'next_station/rspec'\n"))
    end

    it 'leaves the RSpec helpers out without RSpec, or when asked' do
      expect(generate!('install')).to include('spec/rails_helper.rb not found (no RSpec)')

      write('spec/rails_helper.rb', "require 'rspec/rails'\n")
      generate!('install', '--force', '--skip-rspec')
      expect(read('spec/rails_helper.rb')).to eq("require 'rspec/rails'\n")
    end

    it 'leaves an inline plugins list, and a missing .rubocop.yml, alone' do
      write('.rubocop.yml', "plugins: [rubocop-rails]\n")
      output = generate!('install')

      expect(read('.rubocop.yml')).to eq("plugins: [rubocop-rails]\n")
      expect(output).to include('by hand')

      FileUtils.rm(File.join(root, '.rubocop.yml'))
      expect(generate!('install', '--force')).to include('.rubocop.yml not found')
      expect(exist?('.rubocop.yml')).to be(false)
    end
  end

  describe 'next_station:operation' do
    it 'creates a namespaced operation with a contract, steps in a transaction, and a spec' do
      FileUtils.mkdir_p(File.join(root, 'spec'))
      output = generate!('operation', 'Users::CreateUser', 'email:string', 'age:integer',
                         '--steps', 'find_account', 'create_user', '--transaction')

      expect(read('app/operations/users/create_user.rb')).to eq(<<~RUBY)
        # frozen_string_literal: true

        module Users
          # Describe here the business process this operation runs.
          class CreateUser < NextStation::Operation
            validate_with do
              params do
                required(:email).filled(:string)
                required(:age).filled(:integer)
              end
            end

            errors do
              # error_type :not_found do
              #   message en: 'Nothing found for %{id}'
              # end
            end

            process do
              step :validation
              transaction do
                step :find_account
                step :create_user
              end
            end

            def find_account(state)
              # Read state.params, keep what the next steps need in state[...], or stop with error!(type: ...).
              state
            end

            def create_user(state)
              # Read state.params, stop with error!(type: ...) or log with publish_log(state, :info, '...').
              state[:result] = nil # the value of the Success
              state
            end
          end
        end
      RUBY
      spec = read('spec/operations/users/create_user_spec.rb')
      expect(spec).to include('RSpec.describe Users::CreateUser do', "let(:params) { { email: 'text', age: 1 } }",
                              'expect(result).to be_successful_operation',
                              'expect(result).to be_failed_operation(:validation)')
      # No rails_helper.rb requires the matchers the spec uses.
      expect(output).to include('spec/rails_helper.rb does not require next_station/rspec')
      expect(exist?('test/operations/users/create_user_test.rb')).to be(false)
      expect(rubocop_offenses('app/operations/users/create_user.rb', 'spec/operations/users/create_user_spec.rb'))
        .to be_empty
    end

    it 'creates a Minitest test when there is no spec directory, and a working operation' do
      generate!('install')
      generate!('operation', 'Billing::Invoices::Issue', 'invoice_id:integer', 'notify:boolean', 'due_on:date')

      operation = read('app/operations/billing/invoices/issue.rb')
      expect(operation).to include("module Billing\n  module Invoices\n", 'class Issue < ApplicationOperation',
                                   "required(:notify).filled(:bool)\n", "required(:due_on).filled(:date)\n",
                                   "step :validation\n        step :issue\n")
      test = read('test/operations/billing/invoices/issue_test.rb')
      expect(test).to include('class IssueTest < ActiveSupport::TestCase',
                              "Billing::Invoices::Issue.call({ invoice_id: 1, notify: true, due_on: '2026-01-01' })")
      expect(rubocop_offenses('app/operations/billing/invoices/issue.rb',
                              'test/operations/billing/invoices/issue_test.rb')).to be_empty

      expect(call_generated('Billing::Invoices::Issue', invoice_id: 1, notify: true, due_on: '2026-01-01'))
        .to eq(success: true, error_type: nil)
      expect(call_generated('Billing::Invoices::Issue', {})).to eq(success: false, error_type: 'validation')
    end

    it 'leaves out the contract without params, and the test with --skip-test' do
      generate!('operation', 'ping', '--skip-test', '--parent', 'BaseOperation')

      expect(read('app/operations/ping.rb')).to include('class Ping < BaseOperation', "process do\n    step :ping\n")
      expect(read('app/operations/ping.rb')).not_to include('validate_with', 'step :validation')
      expect(Dir[File.join(root, '{spec,test}/**/*')]).to be_empty
    end

    it 'refuses step names that clash with the operation, bad names and unknown types, creating nothing' do
      expect(generate('operation', 'Pay', '--steps', 'call').first).to include('clash with methods', 'call')
      expect(generate('operation', 'Send').first).to include('clash with methods', 'name it with --steps')
      expect(generate('operation', 'Pay', '--steps', 'Charge').first).to include('Invalid step names: Charge')
      expect(generate('operation', 'Pay', 'amount:money').first).to include('Unknown type money for amount')
      expect(Dir[File.join(root, '**/*')]).to be_empty
    end
  end
end
