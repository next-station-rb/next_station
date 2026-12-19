# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/fake_transaction_adapter'
require 'delegate'
require 'tmpdir'

RSpec.describe 'Per operation i18n backend and transaction adapter' do
  # The smallest i18n backend: translations in a Hash, a current locale, no fallbacks.
  let(:backend_class) do
    Struct.new(:translations, :locale, :default_locale) do
      def available?(locale) = translations.key?(locale)

      def template(key, locale)
        value = translations.fetch(locale, {}).dig(*key.split('.'))
        value if value.is_a?(String)
      end
    end
  end

  let(:backend) do
    backend_class.new(
      { es: { 'next_station' => { 'errors' => { 'taken' => 'El correo %{email} ya existe' } } },
        en: { 'next_station' => { 'errors' => { 'taken' => 'The email %{email} is taken' } } } },
      :es, :en
    )
  end

  let(:base_operation) do
    configured = backend
    Class.new(NextStation::Operation) do
      self.i18n_backend = configured
    end
  end

  let(:sign_up) do
    Class.new(base_operation) do
      # No message here: the backend has them, so the default locale check waits until the error is built.
      errors { error_type :taken }

      process { step :create }

      def create(state)
        error!(type: :taken, msg_keys: { email: state.params[:email] })
      end
    end
  end

  describe 'i18n_backend' do
    it 'is inherited by subclasses and absent elsewhere' do
      expect(sign_up.i18n_backend).to be(backend)
      expect(NextStation::Operation.i18n_backend).to be_nil
    end

    it 'gives the locale of a call that gives none, and the messages' do
      error = sign_up.new.call(email: 'a@x.io').error

      expect(error.locale).to eq(:es)
      expect(error.message).to eq('El correo a@x.io ya existe')
      expect(error.message(:en)).to eq('The email a@x.io is taken')
    end

    it 'still lets context[:locale] win' do
      expect(sign_up.new.call({ email: 'a@x.io' }, locale: :en).error.message).to eq('The email a@x.io is taken')
    end

    it 'falls back to the default locale of the backend for a missing locale' do
      expect(sign_up.new.call({ email: 'a@x.io' }, locale: :fr).error.message).to eq('The email a@x.io is taken')
    end

    it 'uses the messages declared in the class when the backend lacks the key' do
      operation = Class.new(base_operation) do
        errors { error_type(:banned) { message es: 'Bloqueado', en: 'Banned' } }
        process { step :ban }
        def ban(_state) = error!(type: :banned)
      end

      expect(operation.new.call.error.message).to eq('Bloqueado')
    end

    it 'leaves the global I18n and other operations alone' do
      other = Class.new(NextStation::Operation) do
        errors { error_type(:taken) { message en: 'Taken' } }
        process { step :create }
        def create(_state) = error!(type: :taken)
      end

      expect(other.new.call.error.message).to eq('Taken')
    end

    it 'defers the default locale check for shared error classes that have one' do
      configured = backend
      shared = Class.new(NextStation::Errors) { self.i18n_backend = configured }

      expect { shared.error_type(:taken) }.not_to raise_error
      expect { Class.new(NextStation::Errors).error_type(:taken) }.to raise_error(NextStation::MissingTranslationError)
    end
  end

  describe 'validation_load_paths' do
    let(:messages_file) do
      path = File.join(Dir.mktmpdir, 'validations.yml')
      File.write(path, <<~YAML)
        es:
          next_station_validations:
            errors:
              filled?: "no puede quedar vacío"
        fr:
          next_station_validations:
            errors:
              filled?: "doit être rempli"
      YAML
      path
    end

    let(:backend_with_files) do
      files = [messages_file]
      Class.new(SimpleDelegator) { define_method(:validation_load_paths) { files } }.new(backend)
    end

    let(:sign_up_with_contract) do
      configured = backend_with_files
      Class.new(NextStation::Operation) do
        self.i18n_backend = configured
        validate_with { params { required(:name).filled(:string) } }
        process do
          step :validation
          step :done
        end
        def done(state) = state.tap { state[:result] = :ok }
      end
    end

    def details(operation, locale)
      operation.new.call({ name: '' }, locale: locale).error.details
    end

    it 'overrides the gem messages and adds languages' do
      expect(details(sign_up_with_contract, :es)).to eq(name: ['no puede quedar vacío'])
      expect(details(sign_up_with_contract, :fr)).to eq(name: ['doit être rempli'])
      expect(details(sign_up_with_contract, :en)).to eq(name: ['must be filled'])
    end

    it 'leaves the contracts of other operations alone' do
      other = Class.new(NextStation::Operation) do
        validate_with { params { required(:name).filled(:string) } }
        process do
          step :validation
        end
      end

      expect(details(other, :es)).to eq(name: ['debe estar lleno'])
    end
  end

  describe 'transaction_adapter' do
    let(:global_adapter) { FakeTransactionAdapter.new }
    let(:own_adapter) { FakeTransactionAdapter.new }

    let(:writer) do
      Class.new(NextStation::Operation) do
        process do
          transaction { step :write }
        end
        after_commit :notify

        def write(state)
          state.context[:db].insert(:row)
          state[:result] = :written
          state
        end

        def notify(state) = state.context[:db].insert(:committed)
      end
    end

    around do |example|
      previous = NextStation.config.transaction_adapter
      NextStation.config.transaction_adapter = global_adapter
      example.run
    ensure
      NextStation.config.transaction_adapter = previous
    end

    it 'defaults to config.transaction_adapter' do
      expect(writer.transaction_adapter).to be(global_adapter)
    end

    it 'runs transaction blocks and after_commit callbacks with the class adapter, inherited by subclasses' do
      writer.transaction_adapter = own_adapter
      child = Class.new(writer)

      expect(child.new.call({}, db: own_adapter)).to be_success
      expect(own_adapter.rows).to eq(%i[row committed])
      expect(child.transaction_adapter).to be(own_adapter)
    end

    it 'can be set to nil to run after_commit callbacks at once' do
      operation = Class.new(NextStation::Operation) do
        self.transaction_adapter = nil
        process { step :noop }
        after_commit :notify
        def noop(state) = state.tap { state[:result] = :done }
        def notify(state) = state.context[:log] << :committed
      end
      log = []

      operation.new.call({}, log: log)

      expect(log).to eq([:committed])
    end
  end
end
