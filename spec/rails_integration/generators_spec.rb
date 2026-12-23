# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require_relative '../support/subprocess'

RSpec.describe 'NextStation generators', :slow do
  let(:root) { Dir.mktmpdir }

  before do
    skip 'railties is not installed' if Gem::Specification.find_all_by_name('railties').empty?
  end

  after { FileUtils.remove_entry(root) }

  # Runs commands (see run_generators.rb) in one process: `install ARGS`, `operation ARGS`, `call CONSTANT JSON`
  # or `rubocop PATHS`.
  # @return [Array(Array(String, Boolean))] Each command's output and whether it succeeded.
  def run(*commands)
    SpecSubprocess.batch(File.expand_path('run_generators.rb', __dir__), root, commands)
  end

  # Runs commands, failing on any generator error, or on RuboCop output that is not offenses (a broken run).
  # @return [Array<String>] Their outputs.
  def generate!(*commands)
    run(*commands).zip(commands).map do |(output, success), command|
      ok = if command.first == 'rubocop' then SpecSubprocess.rubocop_ran?(output)
           else success && !output.match?(/Error|Unknown|clash/)
           end
      raise "#{command.join(' ')} failed:\n#{output}" unless ok

      output
    end
  end

  def read(path) = File.read(File.join(root, path))
  def exist?(path) = File.exist?(File.join(root, path))

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.write(File.join(root, path), content)
  end

  def offenses(output) = SpecSubprocess.offenses(output)
  def outcome(output) = JSON.parse(output.lines.last, symbolize_names: true)

  describe 'next_station:install' do
    it 'creates the base operation and the initializer' do
      _, rubocop = generate!(%w[install], %w[rubocop app/operations/application_operation.rb
                                             config/initializers/next_station.rb])

      expect(read('app/operations/application_operation.rb'))
        .to include('class ApplicationOperation < NextStation::Operation')
      expect(read('config/initializers/next_station.rb')).to include('NextStation.configure do |config|')
      expect(offenses(rubocop)).to be_empty
    end

    it 'adds the cops to .rubocop.yml, once' do
      write('.rubocop.yml', "inherit_gem:\n  rubocop-rails-omakase: rubocop.yml\n")
      generate!(%w[install], %w[install --force])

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
      generate!(%w[install])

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
      generate!(%w[install], %w[install --force])

      expect(read('spec/rails_helper.rb'))
        .to eq(helper.sub("require 'rspec/rails'\n", "require 'rspec/rails'\nrequire 'next_station/rspec'\n"))
    end

    it 'leaves the RSpec helpers out without RSpec, or when asked' do
      expect(generate!(%w[install]).first).to include('spec/rails_helper.rb not found (no RSpec)')

      write('spec/rails_helper.rb', "require 'rspec/rails'\n")
      generate!(%w[install --force --skip-rspec])
      expect(read('spec/rails_helper.rb')).to eq("require 'rspec/rails'\n")
    end

    it 'leaves an inline plugins list, and a missing .rubocop.yml, alone' do
      write('.rubocop.yml', "plugins: [rubocop-rails]\n")
      output, = generate!(%w[install])

      expect(read('.rubocop.yml')).to eq("plugins: [rubocop-rails]\n")
      expect(output).to include('by hand')

      FileUtils.rm(File.join(root, '.rubocop.yml'))
      expect(generate!(%w[install --force]).first).to include('.rubocop.yml not found')
      expect(exist?('.rubocop.yml')).to be(false)
    end
  end

  describe 'next_station:operation' do
    it 'creates a namespaced operation with a contract, steps in a transaction, and a spec' do
      FileUtils.mkdir_p(File.join(root, 'spec'))
      output, rubocop = generate!(%w[operation Users::CreateUser email:string age:integer
                                     --steps find_account create_user --transaction],
                                  %w[rubocop app/operations/users/create_user.rb
                                     spec/operations/users/create_user_spec.rb])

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
                              'expect(result).to be_failed_operation(:validation).with_details(include(:email))',
                              'params.delete(:age)')
      # No rails_helper.rb requires the matchers the spec uses.
      expect(output).to include('spec/rails_helper.rb does not require next_station/rspec')
      expect(exist?('test/operations/users/create_user_test.rb')).to be(false)
      expect(offenses(rubocop)).to be_empty
    end

    it 'creates a Minitest test when there is no spec directory, and a working operation' do
      *, rubocop, valid, invalid = generate!(
        %w[install], %w[operation Billing::Invoices::Issue invoice_id:integer notify:boolean due_on:date],
        %w[rubocop app/operations/billing/invoices/issue.rb test/operations/billing/invoices/issue_test.rb],
        ['call', 'Billing::Invoices::Issue', '{"invoice_id":1,"notify":true,"due_on":"2026-01-01"}'],
        %w[call Billing::Invoices::Issue {}]
      )

      operation = read('app/operations/billing/invoices/issue.rb')
      expect(operation).to include("module Billing\n  module Invoices\n", 'class Issue < ApplicationOperation',
                                   "required(:notify).filled(:bool)\n", "required(:due_on).filled(:date)\n",
                                   "step :validation\n        step :issue\n")
      test = read('test/operations/billing/invoices/issue_test.rb')
      expect(test).to include('class IssueTest < ActiveSupport::TestCase',
                              "Billing::Invoices::Issue.call({ invoice_id: 1, notify: true, due_on: '2026-01-01' })",
                              "error = Billing::Invoices::Issue.call({ invoice_id: 1, notify: true }).error\n",
                              'assert_includes error.details, :due_on')
      expect(offenses(rubocop)).to be_empty
      expect(outcome(valid)).to eq(success: true, error_type: nil)
      expect(outcome(invalid)).to eq(success: false, error_type: 'validation')
    end

    it 'leaves out the contract without params, and the test with --skip-test' do
      generate!(%w[operation ping --skip-test --parent BaseOperation])

      expect(read('app/operations/ping.rb')).to include('class Ping < BaseOperation', "process do\n    step :ping\n")
      expect(read('app/operations/ping.rb')).not_to include('validate_with', 'step :validation')
      expect(Dir[File.join(root, '{spec,test}/**/*')]).to be_empty
    end

    it 'refuses step names that clash with the operation, bad names and unknown types, creating nothing' do
      outputs = run(%w[operation Pay --steps call], %w[operation Send], %w[operation Pay --steps Charge],
                    %w[operation Pay amount:money]).map(&:first)

      expect(outputs[0]).to include('clash with methods', 'call')
      expect(outputs[1]).to include('clash with methods', 'name it with --steps')
      expect(outputs[2]).to include('Invalid step names: Charge')
      expect(outputs[3]).to include('Unknown type money for amount')
      expect(Dir[File.join(root, '**/*')]).to be_empty
    end
  end
end
