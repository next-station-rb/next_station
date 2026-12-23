# frozen_string_literal: true

require 'spec_helper'
require 'next_station/rspec'
require 'dry/auto_inject'

RSpec.describe 'next_station/rspec' do
  let(:create_user_class) do
    Class.new(NextStation::Operation) do
      errors do
        error_type :email_taken do
          message en: 'Email %{email} is taken', es: 'El correo %{email} ya existe' # rubocop:disable Style/FormatStringToken
        end
      end

      process { step :create }

      def create(state)
        state[:result] = { id: 1 }
        state
      end
    end
  end

  let(:register_class) do
    child = create_user_class
    Class.new(NextStation::Operation) do
      depends create_user: child

      process { step :register }

      def register(state)
        call_operation(state, dependency(:create_user), with_params: { email: state.params[:email] },
                                                        store_result_in_key: :result)
      end
    end
  end

  let(:not_met) { RSpec::Expectations::ExpectationNotMetError }

  before do
    stub_const('Users::CreateUser', create_user_class)
    stub_const('Users::Register', register_class)
  end

  describe 'fake_operation' do
    let(:create_user) { fake_operation(Users::CreateUser) }

    it 'answers with a success the parent uses' do
      create_user.succeeding(id: 7)

      result = Users::Register.call({ email: 'a@b.c' }, deps: { create_user: create_user })

      expect(result).to be_successful_operation.with(id: 7)
    end

    it 'fails with an error built from the real definition, in the locale of the call' do
      create_user.failing(:email_taken, msg_keys: { email: 'a@b.c' }, details: { email: ['taken'] })

      result = Users::Register.call({ email: 'a@b.c' }, { locale: :es }, deps: { create_user: create_user })

      expect(result).to be_failed_operation(:email_taken)
        .with_message('El correo a@b.c ya existe').with_details(email: ['taken'])
    end

    it 'records each call, with its params and context' do
      create_user.succeeding

      Users::Register.call({ email: 'a@b.c' }, { locale: :es }, deps: { create_user: create_user })

      expect(create_user.calls).to eq([{ params: { email: 'a@b.c' }, context: { locale: :es } }])
      expect(create_user).to have_been_called_with(email: 'a@b.c')
    end

    it 'records calls from several threads' do
      create_user.succeeding
      Array.new(8) { Thread.new { 25.times { create_user.call({}) } } }.each(&:join)

      expect(create_user).to have_been_called.times(200)
    end

    it 'raises, as an operation does with an exception nobody rescued' do
      create_user.raising(IOError, 'disk full')

      expect { Users::Register.call({ email: 'a@b.c' }, deps: { create_user: create_user }) }
        .to raise_error(IOError, 'disk full')
    end

    it 'refuses an error type the real operation does not declare' do
      expect { create_user.failing(:banned) }
        .to raise_error(ArgumentError, /Users::CreateUser declares no error type :banned \(it declares .*:email_taken/)
    end

    it 'refuses a failure whose message misses keys' do
      expect { create_user.failing(:email_taken) }.to raise_error(NextStation::ErrorMessageError, /email/)
    end

    it 'refuses a success value that does not fit the real result_schema' do
      Users::CreateUser.result_schema { attribute :id, NextStation::Types::Integer }

      expect { create_user.succeeding(id: 'x') }.to raise_error(NextStation::ResultShapeError)
      expect(create_user.succeeding(id: 1).call.value.id).to eq(1)
    end

    it 'raises when called before it was given an answer' do
      expect { create_user.call }.to raise_error(NextStation::Testing::FakeOperation::NotConfiguredError,
                                                 /Fake\(Users::CreateUser\) was called but has no answer/)
    end

    it 'stands only for operation classes' do
      expect { fake_operation(String) }.to raise_error(ArgumentError, /stands for an operation class/)
    end

    it 'replaces an operation that Deps injects' do
      container = { 'operations.create_user' => create_user_class.new }
      import = Dry::AutoInject(container)
      parent = Class.new(NextStation::Operation) do
        include import['operations.create_user']

        process { step :register }

        def register(state)
          call_operation(state, create_user, store_result_in_key: :result)
        end
      end

      result = parent.call({}, deps: { create_user: create_user.succeeding(id: 9) })

      expect(result).to be_successful_operation.with(id: 9)
    end
  end

  describe 'stub_operation' do
    it 'replaces an operation the code names by its class' do
      parent = Class.new(NextStation::Operation) do
        process { step :register }

        def register(state)
          call_operation(state, Users::CreateUser, store_result_in_key: :result)
        end
      end
      create_user = stub_operation(Users::CreateUser).failing(:email_taken, msg_keys: { email: 'x@y.z' })

      expect(parent.call).to be_failed_operation(:email_taken).with_message('Email x@y.z is taken')
      expect(Users::CreateUser.call).to be_failed_operation(:email_taken)
      expect(create_user).to have_been_called.times(2)
    end
  end

  describe 'be_successful_operation' do
    let(:failure) { fake_operation(Users::CreateUser).failing(:email_taken, msg_keys: { email: 'a@b.c' }).call }

    it 'matches the value with any matcher' do
      expect(Users::CreateUser.call).to be_successful_operation.with(include(id: 1))
      expect(Users::CreateUser.call).not_to be_successful_operation.with(id: 2)
    end

    it 'says how a result failed' do
      expect { expect(failure).to be_successful_operation }
        .to raise_error(not_met, 'expected a successful operation, but it failed with :email_taken: ' \
                                 '"Email a@b.c is taken"')
    end

    it 'says what the value was' do
      expect { expect(Users::CreateUser.call).to be_successful_operation.with(id: 2) }
        .to raise_error(not_met, /with \{id: 2\}|with \{:id=>2\}/)
    end

    it 'says when it was given something else' do
      expect { expect(nil).to be_successful_operation }.to raise_error(not_met, /got nil, which is not a NextStation::Result/)
    end
  end

  describe 'be_failed_operation' do
    let(:validating_class) do
      Class.new(NextStation::Operation) do
        validate_with { params { required(:email).filled(:string) } }
        process { step :validation }
      end
    end

    it 'matches any failure, a type, the message and the details' do
      result = validating_class.call({})

      expect(result).to be_failed_operation
      expect(result).to be_failed_operation(:validation).with_details(email: ['is missing'])
      expect(result).to be_failed_operation(:validation).with_message(/parameters are invalid/)
      expect(result).not_to be_failed_operation(:email_taken)
    end

    it 'says what the result was' do
      expect { expect(validating_class.call({})).to be_failed_operation(:email_taken) }
        .to raise_error(not_met,
                        /a failed operation of type :email_taken, but it failed with :validation: .*\n  details: /)
      expect { expect(Users::CreateUser.call).to be_failed_operation }
        .to raise_error(not_met, /expected a failed operation, but it succeeded with/)
    end
  end

  describe 'publish_log' do
    let(:logging_class) do
      Class.new(NextStation::Operation) do
        process { step :work }

        def work(state)
          publish_log state, :info, 'User created', user_id: 1
          state[:result] = true
          state
        end
      end
    end

    it 'matches the level, message, payload and step' do
      expect { logging_class.call }.to publish_log(:info, /created/).with_payload(include(user_id: 1)).in_step(:work)
      expect { logging_class.call }.to publish_log
      expect { logging_class.call }.not_to publish_log(:error)
    end

    it 'lists what was logged when it fails' do
      expect { expect { logging_class.call }.to publish_log(:warn) }
        .to raise_error(not_met,
                        /to publish a log at :warn, but it logged:\n  :info "User created" \(step :work/)
    end

    it 'says when nothing was logged' do
      expect { expect { nil }.to publish_log }.to raise_error(not_met, /but nothing was logged/)
    end

    it 'lets an outer capture see the logs of an inner one' do
      expect { expect { logging_class.call }.to publish_log(:info) }.to publish_log(:info, 'User created')
    end

    it 'keeps captures in other threads apart' do
      expect do
        Thread.new { logging_class.call }.join
      end.not_to publish_log
    end
  end

  describe 'have_been_called' do
    let(:create_user) { fake_operation(Users::CreateUser).succeeding }

    it 'says how the fake was called' do
      create_user.call(email: 'a@b.c')

      expect { expect(create_user).to have_been_called_with(email: 'z') }
        .to raise_error(not_met, /to have been called with .*, but it was called with:\n  \{/)
      expect { expect(create_user).not_to have_been_called }.to raise_error(not_met, /not to have been called/)
    end

    it 'counts the calls' do
      expect(create_user).not_to have_been_called
      create_user.call

      expect(create_user).to have_been_called.once
    end

    it 'checks fake operations only' do
      expect { expect(Users::CreateUser.new).to have_been_called }
        .to raise_error(ArgumentError, /checks a fake operation/)
    end
  end

  describe 'be_successful_operation, with a result_schema the value does not match' do
    subject(:result) { operation.call }

    let(:operation) do
      Class.new(Users::CreateUser) do
        result_schema { attribute :id, NextStation::Types::String }
      end
    end

    it 'does not read the value on its own' do
      expect(result).to be_successful_operation
    end

    it 'raises when it reads the value' do
      expect { expect(result).to be_successful_operation.with(include(id: 1)) }
        .to raise_error(NextStation::ResultShapeError, /invalid type for :id/)
    end
  end
end
