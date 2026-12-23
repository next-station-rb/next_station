# frozen_string_literal: true

require 'spec_helper'
require 'json'

begin
  require 'hanami/action'
  require 'rack/mock'
  HANAMI_ACTION_AVAILABLE = true
rescue LoadError
  HANAMI_ACTION_AVAILABLE = false
end

RSpec.describe 'NextStation::Action', if: HANAMI_ACTION_AVAILABLE do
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

  let(:base_action) do
    operation = create_user
    Class.new(Hanami::Action) do
      include NextStation::Action

      config.formats.accept :json
      error_status email_taken: :conflict, not_found: 404

      define_method(:operation) { operation }

      def handle(request, response)
        render_result response, operation.new.call(request.params[:user]), status: :created
      end
    end
  end

  let(:valid_user) { { email: 'new@x.io', password: 'secret' } }

  def post(action_class, user)
    env = Rack::MockRequest.env_for(
      '/users', method: 'POST', input: JSON.generate(user: user), 'CONTENT_TYPE' => 'application/json'
    )
    status, headers, body = action_class.new.call(env)
    text = +''
    body.each { text << _1 }
    [status, headers, text.empty? ? nil : JSON.parse(text)]
  end

  describe 'render_result' do
    it 'renders a Success as JSON with the given status' do
      status, headers, body = post(base_action, valid_user)

      expect([status, body]).to eq([201, { 'id' => 1, 'email' => 'new@x.io' }])
      expect(headers['content-type']).to start_with('application/json')
    end

    it 'answers with an empty body when the Success value is nil' do
      status, _headers, body = post(base_action, valid_user.merge(email: 'empty@x.io'))

      expect([status, body]).to eq([201, nil])
    end

    it 'serializes the value with the block' do
      action = Class.new(base_action) do
        def handle(request, response)
          render_result(response, operation.new.call(request.params[:user])) { |user| { user_id: user[:id] } }
        end
      end

      expect(post(action, valid_user)).to match([200, anything, { 'user_id' => 1 }])
    end

    it 'renders a value that converts to a Hash as that Hash' do
      user_struct = Struct.new(:id, :email) { alias_method :to_hash, :to_h }
      action = Class.new(base_action) do
        define_method(:handle) do |_request, response|
          render_result response, NextStation::Result::Success.new(user_struct.new(1, 'new@x.io'))
        end
      end

      expect(post(action, valid_user).last).to eq('id' => 1, 'email' => 'new@x.io')
    end

    it 'maps an error type to its status and never renders msg_keys' do
      status, _headers, body = post(base_action, valid_user.merge(email: 'taken@x.io'))

      expect(status).to eq(409)
      expect(body).to eq(
        'error' => { 'type' => 'email_taken', 'message' => 'The email taken@x.io is taken', 'details' => {},
                     'help_url' => 'https://example.com/help' }
      )
      expect(body.to_s).not_to include('secret')
    end

    it 'accepts numeric statuses' do
      expect(post(base_action, valid_user.merge(email: 'missing@x.io')).first).to eq(404)
    end

    it 'renders validation failures as 422 with their details' do
      status, _headers, body = post(base_action, { email: 'new@x.io' })

      expect(status).to eq(422)
      expect(body['error']).to include('type' => 'validation', 'details' => { 'password' => ['is missing'] })
    end

    it 'uses the default status for types without a mapping' do
      expect(post(base_action, valid_user.merge(email: 'banned@x.io')).first).to eq(422)
    end

    it 'raises on anything that is not a Result' do
      action = Class.new(base_action) { def handle(_request, response) = render_result(response, { id: 1 }) }

      expect { post(action, valid_user) }.to raise_error(ArgumentError, /Expected a NextStation::Result/)
    end
  end

  describe 'error_status' do
    it 'is inherited and can be extended without changing the parent' do
      child = Class.new(base_action) do
        error_status banned: :forbidden
        default_error_status :bad_request
      end

      expect(post(child, valid_user.merge(email: 'banned@x.io')).first).to eq(403)
      expect(post(child, valid_user.merge(email: 'taken@x.io')).first).to eq(409)
      expect(post(base_action, valid_user.merge(email: 'banned@x.io')).first).to eq(422)
      expect(child.next_station_default_error_status).to eq(400)
      expect(base_action.next_station_default_error_status).to eq(422)
    end

    it 'reads a mapping the parent adds after the subclass was defined' do
      child = Class.new(base_action)
      base_action.error_status banned: :forbidden

      expect(post(child, valid_user.merge(email: 'banned@x.io')).first).to eq(403)
    end

    it 'accepts the Hanami status symbols, both names of 422 included' do
      action = Class.new(base_action) { error_status banned: :unprocessable_content, not_found: :unprocessable_entity }

      expect(action.next_station_error_statuses).to include(banned: 422, not_found: 422)
    end

    it 'rejects unknown statuses and non Symbol types when the class is defined' do
      expect { Class.new(base_action) { error_status oops: :not_a_status } }
        .to raise_error(ArgumentError, /Unrecognized status code :not_a_status/)
      expect { Class.new(base_action) { error_status 'oops' => 400 } }
        .to raise_error(ArgumentError, /Error types are Symbols/)
    end
  end

  it 'lets the action match results with the short Success and Failure constants' do
    action = Class.new(base_action)
    # A string, so the method's constant lookup starts at this class, as in an action file.
    action.class_eval <<~RUBY, __FILE__, __LINE__ + 1
      def handle(request, response)
        response.format = :json
        response.body =
          case operation.new.call(request.params[:user])
          in Success(value: { id: })
            JSON.generate(matched: :success, id: id)
          in Failure(type: :email_taken, message:)
            JSON.generate(matched: :taken, message: message)
          in Failure(error:)
            JSON.generate(matched: :other, type: error.type)
          end
      end
    RUBY

    expect(post(action, valid_user).last).to eq('matched' => 'success', 'id' => 1)
    expect(post(action, valid_user.merge(email: 'taken@x.io')).last)
      .to eq('matched' => 'taken', 'message' => 'The email taken@x.io is taken')
    expect(post(action, valid_user.merge(email: 'banned@x.io')).last).to eq('matched' => 'other', 'type' => 'banned')
  end

  it 'keeps the action frozen and the helpers private' do
    action = base_action.new

    expect(action).to be_frozen
    expect(action.public_methods).not_to include(:render_result, :render_success, :render_failure, :error_body)
  end

  # The skill for coding agents gives these keys, and this override.
  describe 'the errors of a rule that belong to no param' do
    let(:range) do
      Class.new(NextStation::Operation) do
        validate_with do
          params { required(:from).filled(:integer) }
          rule(:from) { base.failure('is inverted') }
        end
        process { step :validation }
      end
    end

    let(:action) do
      operation = range
      Class.new(Hanami::Action) do
        include NextStation::Action

        define_method(:handle) { |request, response| render_result(response, operation.call(request.params.to_h)) }
      end
    end

    def details(action) = JSON.parse(action.new.call(from: 1).body.first).dig('error', 'details')

    it 'have the key nil, an empty string in JSON' do
      expect(range.call({ from: 1 }).error.details).to eq(nil => ['is inverted'])
      expect(details(action)).to eq('' => ['is inverted'])
    end

    it 'can be renamed in error_body' do
      renamed = Class.new(action) do
        private

        def error_body(error) = { **super, details: error.details.transform_keys { |key| key || :base } }
      end

      expect(details(renamed)).to eq('base' => ['is inverted'])
    end
  end

  # The skill for coding agents relies on both.
  describe 'the params Hanami gives to the action' do
    it 'takes a hash without Rack keys as the params' do
      response = base_action.new.call(user: valid_user)

      expect(response.status).to eq(201)
      expect(JSON.parse(response.body.first)).to eq('id' => 1, 'email' => 'new@x.io')
    end

    it 'ignores a JSON body when the action does not accept JSON' do
      operation = create_user
      action = Class.new(Hanami::Action) do
        include NextStation::Action

        define_method(:handle) { |request, response| render_result(response, operation.call(request.params[:user])) }
      end

      status, _headers, body = post(action, valid_user)

      expect(status).to eq(422)
      expect(body.dig('error', 'details')).to include('email' => ['is missing'])
    end
  end
end
