# frozen_string_literal: true

require 'spec_helper'
require 'i18n'

RSpec.describe 'Localization' do
  around do |example|
    config = NextStation.config
    saved = { default_locale: config.default_locale, missing_translation: config.missing_translation }
    example.run
  ensure
    config.default_locale = saved[:default_locale]
    config.missing_translation = saved[:missing_translation]
  end

  let(:operation_class) do
    Class.new(NextStation::Operation) do
      errors do
        error_type :email_taken do
          message en: 'Email %{email} is taken', es: 'El correo %{email} ya existe'
        end
      end

      validate_with do
        params do
          required(:email).filled(:string)
          required(:address).hash { required(:city).filled(:string) }
        end
      end

      process do
        step :validation
        step :check_email
      end

      def check_email(state)
        error!(type: :email_taken, msg_keys: { email: state.params[:email] }, details: { field: :email })
      end
    end
  end

  let(:taken) { { email: 'a@b.io', address: { city: 'CDMX' } } }
  let(:invalid) { { email: '', address: {}, password: 's3cret' } }

  describe 'the locale of a call' do
    it 'comes from context[:locale]' do
      expect(operation_class.new.call(taken, locale: :es).error.message).to eq('El correo a@b.io ya existe')
    end

    it 'falls back from a regional locale to its language, for messages and validation details' do
      expect(operation_class.new.call(taken, locale: :'es-MX').error.message).to eq('El correo a@b.io ya existe')

      error = operation_class.new.call(invalid, locale: :'es-MX').error
      expect(error.details).to eq(email: ['debe estar lleno'], address: { city: ['está ausente'] })
    end

    it 'falls back to the default locale when the language has no translation' do
      expect(operation_class.new.call(taken, locale: :fr).error.message).to eq('Email a@b.io is taken')
      expect(operation_class.new.call(invalid, locale: :fr).error.details[:email]).to eq(['must be filled'])
    end

    it 'uses config.default_locale when the call gives none' do
      NextStation.config.default_locale = 'es'

      expect(operation_class.new.call(taken).error.message).to eq('El correo a@b.io ya existe')
      expect(operation_class.new.call(taken).error.locale).to eq(:es)
    end

    it 'is exposed to steps as state.locale' do
      op = Class.new(NextStation::Operation) do
        process { step :read_locale }

        def read_locale(state)
          state[:result] = state.locale
          state
        end
      end

      expect(op.new.call({}, locale: 'es-MX').value).to eq(:'es-MX')
      expect(op.new.call({}).value).to eq(:en)
    end

    it 'is inherited by nested operations' do
      child = operation_class
      parent = Class.new(NextStation::Operation) do
        process { step :call_child }

        define_method(:call_child) { |state| call_operation(state, child, with_params: state.params) }
      end

      expect(parent.new.call(taken, locale: :es).error.message).to eq('El correo a@b.io ya existe')
    end

    it 'rejects the :lang key of NextStation 0.x instead of ignoring it' do
      expect { operation_class.new.call(taken, lang: :es) }.to raise_error(ArgumentError, /renamed to :locale/)
    end
  end

  describe 'config.default_locale' do
    it 'is the locale every declared error type needs' do
      NextStation.config.default_locale = :es

      expect do
        Class.new(NextStation::Operation) { errors { error_type(:only_en) { message en: 'Only English' } } }
      end.to raise_error(NextStation::MissingTranslationError, /default locale \(:es\)/)
    end

    it 'still finds the built-in validation message in English when it has no translation for it' do
      op = operation_class # declared before the default changes, as an app would
      NextStation.config.default_locale = :fr

      error = op.new.call(invalid).error
      expect(error.message).to eq('One or more parameters are invalid. See validation details.')
    end
  end

  describe 'config.missing_translation = :raise' do
    before { NextStation.config.missing_translation = :raise }

    it 'raises instead of answering in another language' do
      expect { operation_class.new.call(taken, locale: :fr) }
        .to raise_error(NextStation::MissingTranslationError, /No :fr translation for error type :email_taken/)
    end

    it 'raises for validation messages too' do
      expect { operation_class.new.call(invalid, locale: :fr) }
        .to raise_error(NextStation::MissingTranslationError, /No :fr translation for the validation messages/)
    end

    it 'still accepts a regional locale whose language has the translation' do
      expect(operation_class.new.call(taken, locale: :'es-MX').error.message).to eq('El correo a@b.io ya existe')
    end

    it 'accepts only :fallback or :raise' do
      expect { NextStation.config.missing_translation = :ignore }.to raise_error(ArgumentError, /fallback/)
    end
  end

  describe 'Error#message(locale)' do
    it 'builds the message again in another locale, keeping the details' do
      error = operation_class.new.call(taken, locale: :es).error

      expect(error.message).to eq('El correo a@b.io ya existe')
      expect(error.message(:en)).to eq('Email a@b.io is taken')
      expect(error.message('es')).to eq('El correo a@b.io ya existe')
      expect(error.details).to eq(field: :email)
    end

    it 'works on an error coming from a nested operation that the parent does not declare' do
      child = operation_class
      parent = Class.new(NextStation::Operation) do
        process { step :call_child }

        define_method(:call_child) { |state| call_operation(state, child, with_params: state.params) }
      end

      expect(parent.new.call(taken, locale: :es).error.message(:en)).to eq('Email a@b.io is taken')
    end

    it 'returns the given message when the error was built by hand' do
      error = NextStation::Result::Error.new(type: :oops, message: 'Oops')

      expect(error.message(:es)).to eq('Oops')
    end
  end

  describe 'validation messages' do
    it 'fill %{errors} with one readable line and never with the params' do
      op = Class.new(operation_class) do
        errors { error_type(:validation) { message en: 'Invalid: %{errors}' } }
      end
      error = op.new.call(invalid).error

      expect(error.message).to eq('Invalid: email must be filled; address.city is missing')
      expect(error.msg_keys).to eq(errors: 'email must be filled; address.city is missing')
    end

    it 'are translated for contract classes that inherit from NextStation::Contract' do
      contract = Class.new(NextStation::Contract) { params { required(:name).filled(:string) } }
      op = Class.new(NextStation::Operation) do
        validate_with contract
        process { step :validation }
      end

      expect(op.new.call({ name: '' }, locale: :es).error.details).to eq(name: ['debe estar lleno'])
    end

    it 'fall back to the default locale for a plain dry-validation contract' do
      contract = Class.new(Dry::Validation::Contract) { params { required(:name).filled(:string) } }
      op = Class.new(NextStation::Operation) do
        validate_with contract
        process { step :validation }
      end

      expect(op.new.call({ name: '' }, locale: :es).error.details).to eq(name: ['must be filled'])
    end
  end

  describe 'with config.i18n' do
    around do |example|
      saved_locale = I18n.locale
      saved_load_path = I18n.load_path.dup
      NextStation.config.i18n = true
      I18n.available_locales = %i[en es fr pt]
      I18n.backend.eager_load! # load the files first: translations stored below stand for the app's own files
      I18n.backend.store_translations(:fr, next_station_validations: { errors: { filled?: 'doit être rempli' } })
      example.run
    ensure
      NextStation.config.i18n = false
      I18n.locale = saved_locale
      I18n.load_path = saved_load_path
      I18n.available_locales = nil
      I18n.backend.reload!
    end

    it 'loads the gem translations into I18n.load_path' do
      expect(I18n.load_path).to include(NextStation::Localization::TRANSLATIONS_PATH)
    end

    it 'takes the locale from I18n.locale when the call gives none' do
      I18n.locale = :es

      expect(operation_class.new.call(taken).error.message).to eq('El correo a@b.io ya existe')
      expect(operation_class.new.call(taken, locale: :en).error.message).to eq('Email a@b.io is taken')
    end

    it 'looks up error messages under next_station.errors, the operation key first, before the DSL' do
      stub_const('Users::CreateUser', Class.new(operation_class))
      I18n.backend.store_translations(:es, next_station: { errors: {
                                        email_taken: 'Genérico: %{email}',
                                        'users/create_user': { email_taken: 'Ese correo (%{email}) ya está en uso' }
                                      } })

      expect(Users::CreateUser.new.call(taken, locale: :es).error.message).to eq('Ese correo (a@b.io) ya está en uso')
      expect(operation_class.new.call(taken, locale: :es).error.message).to eq('Genérico: a@b.io')
      expect(operation_class.new.call(taken, locale: :en).error.message).to eq('Email a@b.io is taken')
    end

    it "falls back to a parent operation's key, after the subclass's own" do
      stub_const('Users::CreateUser', Class.new(operation_class))
      stub_const('Users::CreateAdmin', Class.new(Users::CreateUser))
      stub_const('Users::CreateGuest', Class.new(Users::CreateUser))
      I18n.backend.store_translations(:es, next_station: { errors: {
                                        'users/create_user': { email_taken: 'Ese correo (%{email}) ya está en uso' },
                                        'users/create_guest': { email_taken: 'Invitado ya registrado: %{email}' }
                                      } })

      expect(Users::CreateAdmin.new.call(taken, locale: :es).error.message).to eq('Ese correo (a@b.io) ya está en uso')
      expect(Users::CreateGuest.new.call(taken, locale: :es).error.message).to eq('Invitado ya registrado: a@b.io')
      expect(Class.new(Users::CreateUser).new.call(taken, locale: :es).error.message)
        .to eq('Ese correo (a@b.io) ya está en uso')
    end

    it 'lets an error type live only in the locale files' do
      I18n.backend.store_translations(:en, next_station: { errors: { banned: 'You are banned' } })
      op = Class.new(NextStation::Operation) do
        errors { error_type :banned }
        process { step(:ban) }
        def ban(_state) = error!(type: :banned)
      end

      expect(op.new.call({}).error.message).to eq('You are banned')
    end

    it 'lets the app add a language to the validation messages, or override one' do
      I18n.backend.store_translations(:es, next_station_validations: { errors: { filled?: 'no puede quedar vacío' } })

      expect(operation_class.new.call(invalid, locale: :fr).error.details[:email]).to eq(['doit être rempli'])
      expect(operation_class.new.call(invalid, locale: :es).error.details[:email]).to eq(['no puede quedar vacío'])
    end

    it 'does not let I18n answer in its default locale silently for a language without validation messages' do
      NextStation.config.missing_translation = :raise

      expect { operation_class.new.call(invalid, locale: :pt) }
        .to raise_error(NextStation::MissingTranslationError, /No :pt translation for the validation messages/)
    end
  end
end
