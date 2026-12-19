# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe 'NextStation Hanami generators' do
  let(:root) { Dir.mktmpdir }

  # What `hanami new` writes for the files the install command edits.
  let(:app_config) do
    <<~RUBY
      # frozen_string_literal: true

      require "hanami"

      module Probe
        class App < Hanami::App
          config.logger.stream = File::NULL
        end
      end
    RUBY
  end
  let(:base_action) do
    <<~RUBY
      # auto_register: false
      # frozen_string_literal: true

      require "hanami/action"
      require "dry/monads"

      module Probe
        class Action < Hanami::Action
          # Provide `Success` and `Failure` for pattern matching on operation results
          include Dry::Monads[:result]
        end
      end
    RUBY
  end

  before do
    skip 'hanami is not installed' if Gem::Specification.find_all_by_name('hanami').empty?
    write('config/app.rb', app_config)
    write('app/action.rb', base_action)
    write('.rubocop.yml', "AllCops:\n  NewCops: enable\n")
    FileUtils.mkdir_p(File.join(root, 'slices/admin'))
  end

  after { FileUtils.remove_entry(root) }

  def hanami(*args)
    script = File.expand_path('run_generators.rb', __dir__)
    lib = File.expand_path('../../lib', __dir__)
    Open3.capture2e(RbConfig.ruby, '-I', lib, script, root, *args)
  end

  def hanami!(*args)
    output, status = hanami(*args)
    raise "hanami #{args.join(' ')} failed:\n#{output}" unless status.success?

    output
  end

  def read(path) = File.read(File.join(root, path))
  def exist?(path) = File.exist?(File.join(root, path))

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.write(File.join(root, path), content)
  end

  # RuboCop with its defaults and the NextStation cops, on the generated files (see the Rails generators spec).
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
    output, = Open3.capture2e(RbConfig.ruby, Gem.bin_path('rubocop', 'rubocop'), '--config', '.rubocop-spec.yml',
                              '--format', 'emacs', '--cache', 'false', *paths, chdir: root)
    output.lines.grep(/: [CWEF]: /)
  end

  describe 'hanami next_station install' do
    it 'requires the gem, writes the base operation, includes the action module and enables the cops' do
      output = hanami!('next_station', 'install')

      expect(output).to include('Updated config/app.rb', 'Created app/next_station_operation.rb',
                                'Updated app/action.rb', 'Updated .rubocop.yml')
      expect(read('config/app.rb')).to include(%(require "hanami"\nrequire "next_station"\n))
      expect(read('app/next_station_operation.rb'))
        .to include('# auto_register: false', "module Probe\n", 'class NextStationOperation < NextStation::Operation')
      # After Dry::Monads, so NextStation's Success and Failure win in the actions.
      expect(read('app/action.rb'))
        .to include("    include Dry::Monads[:result]\n    include NextStation::Action\n")
      expect(read('.rubocop.yml')).to include("plugins:\n  - next_station:\n      require_path: rubocop/next_station")
      expect(rubocop_offenses('app/next_station_operation.rb')).to be_empty
    end

    it 'changes nothing when run again' do
      hanami!('next_station', 'install')
      before = %w[config/app.rb app/action.rb app/next_station_operation.rb .rubocop.yml].to_h { |p| [p, read(p)] }

      output = hanami!('next_station', 'install')

      expect(output.lines.grep(/^Skipped/).size).to eq(4)
      before.each { |path, content| expect(read(path)).to eq(content) }
    end

    it 'leaves the action and .rubocop.yml alone when asked' do
      hanami!('next_station', 'install', '--skip-action', '--skip-rubocop')

      expect(read('app/action.rb')).to eq(base_action)
      expect(read('.rubocop.yml')).not_to include('next_station')
    end

    it 'writes the base operation of a slice, under the app one' do
      hanami!('next_station', 'install')
      hanami!('next_station', 'install', '--slice=admin')

      expect(read('slices/admin/next_station_operation.rb'))
        .to include("module Admin\n", 'class NextStationOperation < Probe::NextStationOperation')
    end

    it 'refuses a slice that does not exist' do
      output, status = hanami('next_station', 'install', '--slice=billing')

      expect(status).not_to be_success
      expect(output).to include('There is no slice billing')
    end
  end

  describe 'hanami next_station operation' do
    before { hanami!('next_station', 'install') }

    it 'creates an operation under the app namespace, with a spec, that runs' do
      output = hanami!('next_station', 'operation', 'operations.users.create_user', 'email:string', 'age:integer',
                       '--steps=find_account,create_user')

      expect(output).to include('Created app/operations/users/create_user.rb',
                                'Created spec/operations/users/create_user_spec.rb')
      expect(read('app/operations/users/create_user.rb')).to include(
        "module Probe\n  module Operations\n    module Users\n",
        'class CreateUser < Probe::NextStationOperation',
        'required(:email).filled(:string)', 'step :find_account', 'def create_user(state)'
      )
      expect(read('spec/operations/users/create_user_spec.rb')).to include(
        'RSpec.describe Probe::Operations::Users::CreateUser do', "let(:params) { { email: 'text', age: 1 } }"
      )

      expect(rubocop_offenses('app/operations/users/create_user.rb', 'spec/operations/users/create_user_spec.rb'))
        .to be_empty

      call = ->(params) { JSON.parse(hanami!('call', 'Probe::Operations::Users::CreateUser', params).lines.last) }
      expect(call.call('{"email":"a@b.c","age":1}')).to eq('success' => true, 'error_type' => nil)
      expect(call.call('{}')).to eq('success' => false, 'error_type' => 'validation')
    end

    it 'creates a slice operation under the slice base, with its spec under spec/slices' do
      hanami!('next_station', 'install', '--slice=admin')
      hanami!('next_station', 'operation', 'operations.bans.ban_user', 'user_id:integer', '--slice=admin',
              '--transaction')

      expect(read('slices/admin/operations/bans/ban_user.rb'))
        .to include("module Admin\n", 'class BanUser < Admin::NextStationOperation',
                    "transaction do\n            step :ban_user\n")
      expect(rubocop_offenses('slices/admin/next_station_operation.rb', 'slices/admin/operations/bans/ban_user.rb',
                              'spec/slices/admin/operations/bans/ban_user_spec.rb')).to be_empty
    end

    it 'takes the parent from --parent, and skips the spec with --skip-tests' do
      hanami!('next_station', 'operation', 'ping', '--parent=NextStation::Operation', '--skip-tests')

      expect(read('app/ping.rb')).to include('class Ping < NextStation::Operation')
      expect(read('app/ping.rb')).not_to include('validate_with')
      expect(exist?('spec/ping_spec.rb')).to be(false)
    end

    it 'refuses bad arguments and existing files, creating nothing' do
      hanami!('next_station', 'operation', 'ping')
      original = read('app/ping.rb')

      refusals = [
        [%w[ping], 'app/ping.rb already exists (use --force to overwrite it)'],
        [%w[users.call], 'clash with methods of NextStation::Operation: call'],
        [%w[users.add email:wat], 'Unknown type wat for email'],
        [%w[users.add --steps=Bad], 'Invalid step names: Bad']
      ]
      refusals.each do |args, message|
        output, status = hanami('next_station', 'operation', *args)
        expect(status).not_to be_success
        expect(output).to include(message)
      end
      expect(read('app/ping.rb')).to eq(original)
      expect(exist?('app/users')).to be(false)
    end
  end
end
