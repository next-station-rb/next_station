# frozen_string_literal: true

require 'spec_helper'
require 'digest'
require 'tmpdir'
require 'yaml'
require_relative '../support/subprocess'

RSpec.describe 'NextStation Hanami generators', :slow do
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

  # What hanami-rspec writes.
  let(:hanami_spec_helper) do
    <<~RUBY
      # frozen_string_literal: true

      require "pathname"
      SPEC_ROOT = Pathname(__dir__).realpath.freeze

      ENV["HANAMI_ENV"] ||= "test"
      require "hanami/prepare"

      SPEC_ROOT.glob("support/**/*.rb").each { |f| require f }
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

  # Runs commands (see run_generators.rb) in one process: what follows `hanami`, `call CONSTANT JSON` or
  # `rubocop PATHS`.
  # @return [Array(Array(String, Boolean))] Each command's output and whether it succeeded.
  def run(*commands)
    SpecSubprocess.batch(File.expand_path('run_generators.rb', __dir__), root, commands)
                  .map { |output, success| [normalize(output), success] }
  end

  # Runs a command with these environment variables.
  def run_in(env, command)
    SpecSubprocess.ruby(File.expand_path('run_generators.rb', __dir__), root, *command, env: env)
  end

  # Hanami 3.1 reports a file as `  create  PATH`, and 3.0 as `Created PATH`.
  def normalize(output)
    output.gsub(/^ *create  /, 'Created ').gsub(/^ *update  /, 'Updated ')
  end

  # Runs commands, failing on any error, or on RuboCop output that is not offenses (a broken run).
  # @return [Array<String>] Their outputs.
  def hanami!(*commands)
    run(*commands).zip(commands).map do |(output, success), command|
      ok = command.first == 'rubocop' ? SpecSubprocess.rubocop_ran?(output) : success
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

  describe 'hanami next_station install' do
    it 'requires the gem, writes the base operation, includes the action module and enables the cops' do
      output, rubocop = hanami!(%w[next_station install], %w[rubocop app/next_station_operation.rb])

      expect(output).to include('Updated config/app.rb', 'Created app/next_station_operation.rb',
                                'Updated app/action.rb', 'Updated .rubocop.yml')
      expect(read('config/app.rb')).to include(%(require "hanami"\nrequire "next_station"\n))
      expect(read('app/next_station_operation.rb'))
        .to include('# auto_register: false', "module Probe\n", 'class NextStationOperation < NextStation::Operation')
      # After Dry::Monads, so NextStation's Success and Failure win in the actions.
      expect(read('app/action.rb'))
        .to include("    include Dry::Monads[:result]\n    include NextStation::Action\n")
      expect(read('.rubocop.yml')).to include("plugins:\n  - next_station:\n      require_path: rubocop/next_station")
      expect(offenses(rubocop)).to be_empty
    end

    it 'changes nothing when run again' do
      first, second = hanami!(%w[next_station install], %w[next_station install])
      created = first.lines.grep(/^(Created|Updated)/).map { |line| line.split.last }

      expect(created.grep_v(/^(\.agents|AGENTS\.md)/))
        .to contain_exactly('config/app.rb', 'app/next_station_operation.rb', 'app/action.rb', '.rubocop.yml')
      expect(second.lines.grep(/^Skipped/).size).to eq(8)
      expect(second).not_to match(/^(Created|Updated)/)
    end

    it 'leaves the action, .rubocop.yml and spec/ alone when asked' do
      write('spec/spec_helper.rb', hanami_spec_helper)
      hanami!(%w[next_station install --skip-action --skip-rubocop --skip-rspec])

      expect(read('app/action.rb')).to eq(base_action)
      expect(read('.rubocop.yml')).not_to include('next_station')
      expect(exist?('spec/support/next_station.rb')).to be(false)
    end

    it 'requires the RSpec helpers in spec/support, which the spec_helper of hanami-rspec loads, once' do
      write('spec/spec_helper.rb', hanami_spec_helper)

      first, second = hanami!(%w[next_station install], %w[next_station install])

      expect(first).to include('Created spec/support/next_station.rb')
      expect(read('spec/support/next_station.rb'))
        .to eq("# frozen_string_literal: true\n\nrequire 'next_station/rspec'\n")
      expect(second).to include('Skipped spec/spec_helper.rb: already requires')
      expect(read('spec/spec_helper.rb')).to eq(hanami_spec_helper)
    end

    it 'requires the RSpec helpers in a spec_helper that does not load spec/support' do
      write('spec/spec_helper.rb', %(require "hanami/prepare"\n\nRSpec.configure { |config| config.order = :random }\n))
      hanami!(%w[next_station install])

      expect(read('spec/spec_helper.rb')).to start_with(%(require "hanami/prepare"\nrequire 'next_station/rspec'\n\n))
      expect(exist?('spec/support/next_station.rb')).to be(false)
    end

    it 'skips the RSpec helpers without RSpec' do
      expect(hanami!(%w[next_station install]).first).to include('Skipped spec/spec_helper.rb: not found (no RSpec)')
    end

    it 'writes the skill and the sub agent in .agents, and nothing for tools the app does not use' do
      output, = hanami!(%w[next_station install])

      expect(output).to include('Created .agents/skills/next-station/SKILL.md',
                                'Created .agents/skills/next-station/references/testing.md',
                                'Created .agents/agents/next-station.md')
      expect(%w[.opencode .claude .cursor .gemini .codex].select { |dir| exist?(dir) }).to be_empty
    end

    it 'adds the sub agent of the tools the app uses, or of those --agents names' do
      write('opencode.json', '{}')
      hanami!(%w[next_station install], %w[next_station install --agents=claude,codex])

      expect(read('.opencode/agents/next-station.md')).to include("mode: subagent\n")
      expect(read('.claude/skills/next-station/SKILL.md')).to eq(read('.agents/skills/next-station/SKILL.md'))
      expect(exist?('.claude/agents/next-station.md')).to be(true)
      expect(exist?('.codex/agents/next-station.toml')).to be(true)
      expect(exist?('.cursor')).to be(false)
    end

    it 'keeps edited agent files unless --update-agents is given' do
      write('.agents/skills/next-station/SKILL.md', 'edited')
      write('.agents/agents/next-station.md', 'edited')

      hanami!(%w[next_station install])
      expect(read('.agents/skills/next-station/SKILL.md')).to eq('edited')
      expect(read('.agents/agents/next-station.md')).to eq('edited')

      hanami!(%w[next_station install --update-agents])
      expect(read('.agents/skills/next-station/SKILL.md')).to include('name: next-station')
      expect(read('.agents/agents/next-station.md')).to include('name: next-station')
    end

    it 'adds a note to AGENTS.md, and to the CLAUDE.md the app has, keeping what they say' do
      write('AGENTS.md', "# Probe\n")
      write('CLAUDE.md', 'Be brief.')
      write('GEMINI.md', "@AGENTS.md\n")
      hanami!(%w[next_station install], %w[next_station install --update-agents])

      expect(read('AGENTS.md')).to start_with("# Probe\n\n<!-- next_station:start -->\n")
        .and include('`Probe::NextStationOperation`', 'never with `hanami generate operation`',
                     'If you add a column')
      expect(read('AGENTS.md').scan('next_station:start').size).to eq(1)
      expect(read('CLAUDE.md')).to start_with("Be brief.\n\n<!-- next_station:start -->\n")
      expect(read('GEMINI.md')).to eq("@AGENTS.md\n")
    end

    it 'enables the dry-operation cop, unless the app already configures it' do
      hanami!(%w[next_station install])
      expect(YAML.safe_load(read('.rubocop.yml')))
        .to include('AllCops' => { 'NewCops' => 'enable' }, 'NextStation/DryOperationParent' => { 'Enabled' => true })

      disabled = read('.rubocop.yml').sub('Enabled: true', 'Enabled: false')
      write('.rubocop.yml', disabled)
      hanami!(%w[next_station install])
      expect(read('.rubocop.yml')).to eq(disabled)
    end

    it 'updates them by itself when a command runs after the gem changed, in development only' do
      hanami!(%w[next_station install])
      skill = '.agents/skills/next-station/SKILL.md'
      installed = read(skill)
      manifest = JSON.parse(read('.agents/next-station.json'))
      manifest['groups'].each_value { |group| group['gem_version'] = '0.9.0' }
      manifest['groups']['.agents/skills/next-station']['files'][skill] = Digest::SHA256.hexdigest('old')
      write('.agents/next-station.json', JSON.generate(manifest))
      write(skill, 'old')

      run_in({ 'CI' => 'true' }, %w[version])
      run_in({ 'CI' => nil, 'HANAMI_ENV' => 'production' }, %w[version])
      expect(read(skill)).to eq('old')

      run_in({ 'CI' => nil, 'HANAMI_ENV' => nil, 'RACK_ENV' => nil }, %w[version])
      expect(read(skill)).to eq(installed)
    end

    it 'writes no agent files with --skip-agents, and refuses unknown agents before writing anything' do
      (output, success), = run(%w[next_station install --agents=clippy])

      expect(success).to be(false)
      expect(output).to include('Unknown agents: clippy. Use: opencode, claude, cursor, gemini, codex')
      expect(exist?('app/next_station_operation.rb')).to be(false)

      hanami!(%w[next_station install --skip-agents])
      expect(exist?('app/next_station_operation.rb')).to be(true)
      expect(exist?('.agents')).to be(false)
      expect(exist?('AGENTS.md')).to be(false)
    end

    it 'shows its examples in the help, without deprecation warnings' do
      # The help exits, with a status that depends on the version of dry-cli.
      (output,), = run(%w[next_station install --help])

      expect(output).to include('--agents=opencode,claude', 'Also .opencode/agents')
      expect(output).not_to include('deprecated')
    end

    it 'writes the base operation of a slice, under the app one' do
      hanami!(%w[next_station install], %w[next_station install --slice=admin])

      expect(read('slices/admin/next_station_operation.rb'))
        .to include("module Admin\n", 'class NextStationOperation < Probe::NextStationOperation')
    end

    it 'refuses a slice that does not exist' do
      output, success = run(%w[next_station install --slice=billing]).first

      expect(success).to be(false)
      expect(output).to include('There is no slice billing')
    end
  end

  describe 'hanami next_station operation' do
    before { write('spec/spec_helper.rb', hanami_spec_helper) }

    # The generated spec, run by RSpec in the app, with NextStation's matchers.
    def rspec(*paths)
      SpecSubprocess.ruby(Gem.bin_path('rspec-core', 'rspec'), '--require', 'spec_helper', *paths, chdir: root)
    end

    it 'creates an operation under the app namespace, with a spec, that runs' do
      _, output = hanami!(%w[next_station install],
                          %w[next_station operation operations.users.create_user email:string age:integer
                             --steps=find_account,create_user])
      # In a new process: the CLI already set up the app's autoloader, before app/operations existed.
      rubocop, valid, invalid = hanami!(
        %w[rubocop app/operations/users/create_user.rb spec/operations/users/create_user_spec.rb],
        ['call', 'Probe::Operations::Users::CreateUser', '{"email":"a@b.c","age":1}'],
        %w[call Probe::Operations::Users::CreateUser {}]
      )

      expect(output).to include('Created app/operations/users/create_user.rb',
                                'Created spec/operations/users/create_user_spec.rb')
      expect(read('app/operations/users/create_user.rb')).to include(
        "module Probe\n  module Operations\n    module Users\n",
        'class CreateUser < Probe::NextStationOperation',
        'required(:email).filled(:string)', 'step :find_account', 'def create_user(state)'
      )
      expect(read('spec/operations/users/create_user_spec.rb')).to include(
        'RSpec.describe Probe::Operations::Users::CreateUser do', "let(:params) { { email: 'text', age: 1 } }",
        'expect(result).to be_successful_operation',
        'expect(result).to be_failed_operation(:validation).with_details(include(:email))', 'params.delete(:age)'
      )
      expect(output).not_to include('Warning')
      spec_output, status = rspec('spec/operations/users/create_user_spec.rb')
      expect(status).to be_success, spec_output
      expect(spec_output).to include('3 examples, 0 failures')

      expect(offenses(rubocop)).to be_empty
      expect(JSON.parse(valid.lines.last)).to eq('success' => true, 'error_type' => nil)
      expect(JSON.parse(invalid.lines.last)).to eq('success' => false, 'error_type' => 'validation')
    end

    it 'creates a slice operation under the slice base, with its spec under spec/slices' do
      *, rubocop = hanami!(
        %w[next_station install], %w[next_station install --slice=admin],
        %w[next_station operation operations.bans.ban_user user_id:integer --slice=admin --transaction],
        %w[rubocop slices/admin/next_station_operation.rb slices/admin/operations/bans/ban_user.rb
           spec/slices/admin/operations/bans/ban_user_spec.rb]
      )

      expect(read('slices/admin/operations/bans/ban_user.rb'))
        .to include("module Admin\n", 'class BanUser < Admin::NextStationOperation',
                    "transaction do\n            step :ban_user\n")
      expect(offenses(rubocop)).to be_empty
    end

    it 'warns when the generated spec cannot find the matchers' do
      expect(hanami!(%w[next_station install --skip-rspec], %w[next_station operation ping]).last)
        .to include('Warning: spec/ does not require next_station/rspec', 'run hanami next_station install')
    end

    it 'takes the parent from --parent, and skips the spec with --skip-tests' do
      hanami!(%w[next_station install], %w[next_station operation ping --parent=NextStation::Operation --skip-tests])

      expect(read('app/ping.rb')).to include('class Ping < NextStation::Operation')
      expect(read('app/ping.rb')).not_to include('validate_with')
      expect(exist?('spec/ping_spec.rb')).to be(false)
    end

    it 'refuses bad arguments and existing files, creating nothing' do
      refusals = {
        %w[ping] => 'app/ping.rb already exists (use --force to overwrite it)',
        %w[users.call] => 'clash with methods of NextStation::Operation: call',
        %w[users.add email:wat] => 'Unknown type wat for email',
        %w[users.add --steps=Bad] => 'Invalid step names: Bad'
      }
      _, created, *results = run(%w[next_station install], %w[next_station operation ping],
                                 *refusals.keys.map { |args| ['next_station', 'operation', *args] })

      expect(created.last).to be(true)
      results.zip(refusals.values).each do |(output, success), message|
        expect(success).to be(false)
        expect(output).to include(message)
      end
      expect(read('app/ping.rb')).to include('class Ping')
      expect(created.first).to include('Created app/ping.rb')
      expect(exist?('app/users')).to be(false)
    end
  end
end
