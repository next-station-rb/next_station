# frozen_string_literal: true

require 'spec_helper'
require 'json'
require_relative '../support/subprocess'

RSpec.describe 'NextStation::HanamiExtension' do
  # The app boots once per env for the whole run (see SpecSubprocess.report): the examples only read its report.
  def boot(env = {})
    SpecSubprocess.report(File.expand_path('boot_app.rb', __dir__), env)
  end

  before do
    skip 'hanami is not installed' if Gem::Specification.find_all_by_name('hanami').empty?
  end

  context 'with the default options' do
    subject(:report) { boot }

    it 'takes the environment from Hanami.env and logs through the app logger, structured' do
      expect(report).to include('environment' => 'development', 'logger_is_app_logger' => true,
                                'structured_logging' => true)
    end

    it 'gives each operation the i18n component of its slice, shared by subclasses in the same slice' do
      expect(report).to include('app_backend' => 'NextStation::HanamiExtension::SliceI18n',
                                'child_shares_backend' => true, 'admin_backend_differs' => true,
                                'shared_errors_backend' => 'NextStation::HanamiExtension::SliceI18n')
    end

    it 'takes error messages and the current locale from the slice i18n' do
      expect(report).to include('default_locale_message' => 'There is already an account for taken@x.io',
                                'slice_locale_message' => 'Ya existe una cuenta con taken@x.io',
                                'admin_message' => 'Cuenta bloqueada')
    end

    it 'lets deps: override what Deps injects, next to the depends of the operation' do
      expect(report['deps']).to eq('default' => 'Hello Ann!', 'overridden' => 'Hey Ann?', 'nested' => 'Hi Bo!')
    end

    it 'takes validation messages from the slice translations, the shared ones included' do
      expect(report['validation']).to eq(
        'app_es' => ['no puede quedar vacío'], 'app_fr' => ['must be filled'],
        'admin_es' => ['no puede quedar vacío'], 'admin_fr' => ['doit être rempli'], 'admin_en' => ['must be filled']
      )
    end

    it 'runs transactions on the slice database and after_commit once it commits' do
      expect(report).to include('adapter' => 'NextStation::Transactions::SequelAdapter', 'success' => true,
                                'users' => ['new@x.io'], 'notified' => [false])
    end

    it 'refuses transactions in a slice without a database and runs after_commit at once there' do
      expect(report).to include('admin_transaction_error' => 'There is no database to open a transaction on',
                                'admin_after_commit' => ['reminded'])
    end

    it 'hands Hanami the fields, so its filters apply and the params never appear' do
      custom = report['log'].find { |line| line['event'] == 'log.custom' }

      expect(custom).to include('message' => 'User inserted', 'step_name' => 'insert',
                                'payload' => { 'password' => '[FILTERED]' })
      expect(report['log'].to_s).not_to include('secret')
    end
  end

  it 'keeps a logger set with NextStation.configure' do
    expect(boot('NEXT_STATION_OWN_LOGGER' => 'true'))
      .to include('logger_is_own' => true, 'logger_is_app_logger' => false, 'structured_logging' => false)
  end

  it 'leaves transactions alone when turned off' do
    report = boot('NEXT_STATION_TRANSACTIONS' => 'false')

    expect(report['adapter']).to be_nil
  end
end
