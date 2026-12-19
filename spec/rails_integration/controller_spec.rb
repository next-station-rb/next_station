# frozen_string_literal: true

require 'spec_helper'
require 'json'

begin
  require 'action_controller'
  require 'rack/mock'
  require 'next_station/controller'
  ACTION_CONTROLLER_AVAILABLE = true
rescue LoadError
  ACTION_CONTROLLER_AVAILABLE = false
end

RSpec.describe 'NextStation::Controller', if: ACTION_CONTROLLER_AVAILABLE do
  let(:create_user) do
    Class.new(NextStation::Operation) do
      errors do
        error_type :email_taken do
          message en: 'The email %{email} is taken'
          help_url 'https://example.com/help'
        end
        error_type(:banned) { message en: 'Banned' }
        error_type(:not_found) { message en: 'Not found' }
      end

      validate_with do
        params do
          required(:email).filled(:string)
          required(:password).filled(:string)
        end
      end

      process do
        step :validation
        step :create
      end

      def create(state)
        email = state.params[:email]
        error!(type: :email_taken, msg_keys: state.params) if email == 'taken@x.io'
        error!(type: :banned) if email == 'banned@x.io'
        error!(type: :not_found) if email == 'missing@x.io'
        state[:result] = email == 'empty@x.io' ? nil : { id: 1, email: email }
        state
      end
    end
  end

  let(:base_controller) do
    operation = create_user
    Class.new(ActionController::API) do
      include NextStation::Controller

      error_status email_taken: :conflict, not_found: 404

      define_method(:operation) { operation }

      def create
        render_result operation.new.call(params.require(:user).permit(:email, :password)), status: :created
      end

      def create_unpermitted
        render_result operation.new.call(params.require(:user))
      end

      def create_unsafe
        render_result operation.new.call(params.require(:user).to_unsafe_h)
      end

      def create_serialized
        render_result(operation.new.call(params.require(:user).permit!)) { |user| { user_id: user[:id] } }
      end

      def self.name = 'UsersController'

      # A string, so the method's constant lookup starts at this class, as in a `class UsersController` file.
      class_eval <<~RUBY, __FILE__, __LINE__ + 1
        def create_with_case
          case operation.new.call(params.require(:user).permit!)
          in Success(value: { id: })
            render json: { matched: :success, id: id }
          in Failure(type: :email_taken, message:)
            render json: { matched: :taken, message: message }
          in Failure(error:)
            render json: { matched: :other, type: error.type }
          end
        end
      RUBY
    end
  end

  def post(controller, action, user)
    env = Rack::MockRequest.env_for(
      "/users/#{action}", method: 'POST', input: JSON.generate(user: user), 'CONTENT_TYPE' => 'application/json'
    )
    status, headers, body = controller.action(action).call(env)
    text = +''
    body.each { text << _1 }
    [status, headers, text.empty? ? nil : JSON.parse(text)]
  end

  let(:valid_user) { { email: 'new@x.io', password: 'secret' } }

  describe 'render_result' do
    it 'renders a Success as JSON with the given status' do
      expect(post(base_controller, :create, valid_user)).to match([201, anything, { 'id' => 1, 'email' => 'new@x.io' }])
    end

    it 'answers with an empty body when the Success value is nil' do
      status, _headers, body = post(base_controller, :create, valid_user.merge(email: 'empty@x.io'))

      expect([status, body]).to eq([201, nil])
    end

    it 'serializes the value with the block' do
      expect(post(base_controller, :create_serialized, valid_user).last).to eq('user_id' => 1)
    end

    it 'maps an error type to its status and never renders msg_keys' do
      status, _headers, body = post(base_controller, :create, valid_user.merge(email: 'taken@x.io'))

      expect(status).to eq(409)
      expect(body).to eq(
        'error' => { 'type' => 'email_taken', 'message' => 'The email taken@x.io is taken', 'details' => {},
                     'help_url' => 'https://example.com/help' }
      )
      expect(body.to_s).not_to include('secret')
    end

    it 'accepts numeric statuses' do
      expect(post(base_controller, :create, valid_user.merge(email: 'missing@x.io')).first).to eq(404)
    end

    it 'renders validation failures as 422 with their details' do
      status, _headers, body = post(base_controller, :create, { email: 'new@x.io' })

      expect(status).to eq(422)
      expect(body['error']).to include('type' => 'validation', 'details' => { 'password' => ['is missing'] })
    end

    it 'uses the default status for types without a mapping' do
      expect(post(base_controller, :create, valid_user.merge(email: 'banned@x.io')).first).to eq(422)
    end

    it 'raises on anything that is not a Result' do
      controller = Class.new(base_controller) { def create = render_result({ id: 1 }) }

      expect { post(controller, :create, valid_user) }.to raise_error(ArgumentError, /Expected a NextStation::Result/)
    end
  end

  describe 'ActionController::Parameters' do
    it 'raises UnfilteredParameters when they were not permitted' do
      expect { post(base_controller, :create_unpermitted, valid_user) }
        .to raise_error(ActionController::UnfilteredParameters)
    end

    it 'lets the contract filter unsafe params' do
      expect(post(base_controller, :create_unsafe, valid_user.merge(admin: true)).last)
        .to eq('id' => 1, 'email' => 'new@x.io')
    end
  end

  describe 'error_status' do
    it 'is inherited and can be extended without changing the parent' do
      child = Class.new(base_controller) do
        error_status banned: :forbidden
        default_error_status :bad_request
      end

      expect(post(child, :create, valid_user.merge(email: 'banned@x.io')).first).to eq(403)
      expect(post(child, :create, valid_user.merge(email: 'taken@x.io')).first).to eq(409)
      expect(post(base_controller, :create, valid_user.merge(email: 'banned@x.io')).first).to eq(422)
      expect(child.next_station_default_error_status).to eq(400)
      expect(base_controller.next_station_default_error_status).to eq(422)
    end

    it 'rejects unknown statuses and non Symbol types when the class is defined' do
      expect { Class.new(base_controller) { error_status oops: :not_a_status } }
        .to raise_error(ArgumentError, /Unrecognized status code/)
      expect { Class.new(base_controller) { error_status 'oops' => 400 } }
        .to raise_error(ArgumentError, /Error types are Symbols/)
    end
  end

  it 'lets the controller match results with the short Success and Failure constants' do
    expect(post(base_controller, :create_with_case, valid_user).last).to eq('matched' => 'success', 'id' => 1)
    expect(post(base_controller, :create_with_case, valid_user.merge(email: 'taken@x.io')).last)
      .to eq('matched' => 'taken', 'message' => 'The email taken@x.io is taken')
    expect(post(base_controller, :create_with_case, valid_user.merge(email: 'banned@x.io')).last)
      .to eq('matched' => 'other', 'type' => 'banned')
  end

  it 'adds no routable actions' do
    expect(base_controller.action_methods.to_a).to contain_exactly(
      'create', 'create_unpermitted', 'create_unsafe', 'create_serialized', 'create_with_case', 'operation'
    )
  end
end
