# frozen_string_literal: true

require 'spec_helper'
require 'next_station/rspec'

RSpec.describe NextStation::DroppedParams do
  let(:operation) do
    Class.new(NextStation::Operation) do
      validate_with do
        params do
          required(:email).filled(:string)
          optional(:settings).filled(:hash)
          optional(:address).hash { required(:city).filled(:string) }
          optional(:items).array(:hash) { required(:id).filled(:integer) }
        end
      end

      process { step :validation }
      result_at :params
    end
  end
  let(:settings) { NextStation.config }

  around do |example|
    original = settings.to_h.slice(:environment, :warn_dropped_params, :ignored_dropped_params)
    settings.environment = 'test'
    example.run
  ensure
    original.each { |key, value| settings.public_send("#{key}=", value) }
  end

  before { stub_const('CreateUser', operation) }

  def call(**extra) = CreateUser.call({ email: 'a@b.c', **extra })

  it 'warns with the name of a param the contract does not declare, and keeps the result' do
    result = nil

    expect { result = call(phone: 'secret') }
      .to publish_log(:warn, 'CreateUser dropped params not in its contract: phone')
      .with_payload(dropped_params: ['phone']).in_step(:validation)
    expect(result).to be_successful_operation.with({ email: 'a@b.c' })
  end

  it 'finds nested ones, once for all the items of an Array' do
    params = { address: { city: 'x', zip: 1 }, items: [{ id: 1, sku: 1 }, { id: 2, sku: 2 }] }

    expect { call(**params) }.to publish_log(:warn, /: address\.zip, items\.sku\z/)
  end

  it 'takes String keys for the ones the contract declares' do
    expect { CreateUser.call({ 'email' => 'a@b.c', 'address' => { 'city' => 'x' } }) }.not_to publish_log
    expect { CreateUser.call({ 'email' => 'a@b.c', 'phone' => 1 }) }.to publish_log(:warn, /: phone\z/)
  end

  it 'says nothing about declared params, free form hashes and invalid params' do
    expect { call(settings: { theme: 'dark' }) }.not_to publish_log
    expect { CreateUser.call({ phone: 1 }) }.not_to publish_log
  end

  it 'escapes the names, which the client chooses' do
    expect { CreateUser.call({ 'email' => 'a@b.c', "x\nERROR fake" => 1 }) }.to publish_log(:warn, /: x\\nERROR fake\z/)
  end

  describe 'config.ignored_dropped_params' do
    it 'leaves out the usual ones by default, at the top level only' do
      usual = described_class::COMMON.to_h { |name| [name, 'x'] }

      expect { call(**usual) }.not_to publish_log
      expect { call(address: { city: 'x', format: 'y' }) }.to publish_log(:warn, /: address\.format\z/)
    end

    it 'takes more names, as Symbols or Strings, and nested ones' do
      settings.ignored_dropped_params += [:ref, 'address.zip']

      expect { call(ref: 1, commit: 1, address: { city: 'x', zip: 1 }) }.not_to publish_log
    end

    it 'can be replaced' do
      settings.ignored_dropped_params = []

      expect { call(commit: 1) }.to publish_log(:warn, /: commit\z/)
    end
  end

  describe 'config.warn_dropped_params' do
    it 'follows the environment by default' do
      warned = %w[development test staging production].select do |name|
        settings.environment = name
        NextStation::Testing::LogCapture.capture { call(phone: 1) }.any?
      end

      expect(warned).to eq(%w[development test])
    end

    it 'turns it on or off in any environment' do
      settings.warn_dropped_params = false
      expect { call(phone: 1) }.not_to publish_log

      settings.environment = 'production'
      settings.warn_dropped_params = true
      expect { call(phone: 1) }.to publish_log(:warn)
    end
  end
end
