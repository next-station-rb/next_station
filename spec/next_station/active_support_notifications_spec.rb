# frozen_string_literal: true

require 'spec_helper'
require 'next_station/active_support_notifications'

RSpec.describe NextStation::ActiveSupportNotifications do
  let(:monitor) { Dry::Monitor::Notifications.new(:as_bridge_probe) }
  let(:received) { [] }
  let(:operation) do
    Class.new(NextStation::Operation) do
      def self.name = 'Users::CreateUser'
      process { step :go }
      def go(state) = state.tap { state[:result] = :ok }
    end
  end
  let!(:original_monitor) { NextStation.config.monitor }

  before { NextStation.config.monitor = monitor }

  after do
    NextStation.config.monitor = original_monitor
    @subscriptions&.each { |subscription| ActiveSupport::Notifications.unsubscribe(subscription) }
  end

  def listen(pattern = /\Aoperation_.*\.next_station\z/)
    @subscriptions = [ActiveSupport::Notifications.subscribe(pattern) { |name, *, payload| received << [name, payload] }]
  end

  it 'publishes every operation event under the Rails event.library naming' do
    described_class.subscribe(monitor)
    listen
    operation.new.call({ email: 'a@b.c' })

    expect(received.map(&:first)).to eq(%w[operation_start.next_station operation_stop.next_station])
    expect(received.last.last).to include(operation: 'Users::CreateUser', duration: kind_of(Numeric))
  end

  it 'masks the filtered keys of the params, the way Rails filter_parameters does' do
    described_class.subscribe(monitor, filter: %i[passw email])
    listen
    operation.new.call({ email: 'a@b.c', password: 's3cret', name: 'Ann' })

    params = received.first.last[:params]
    expect(params).to eq(email: '[FILTERED]', password: '[FILTERED]', name: 'Ann')
    expect(received.last.last).not_to have_key(:params)
  end

  it 'leaves the params untouched without a filter' do
    described_class.subscribe(monitor)
    listen
    operation.new.call({ email: 'a@b.c' })

    expect(received.first.last[:params]).to eq(email: 'a@b.c')
  end

  it 'publishes operation_error.next_station for an unexpected exception' do
    described_class.subscribe(monitor)
    listen
    failing = Class.new(NextStation::Operation) do
      process { step :boom }
      def boom(_state) = raise(ArgumentError, 'bug')
    end

    expect { failing.new.call }.to raise_error(ArgumentError)
    expect(received.map(&:first)).to eq(%w[operation_start.next_station operation_error.next_station])
    expect(received.last.last[:error]).to be_a(ArgumentError)
  end

  it 'works with a custom monitor that lacks some events' do
    expect { described_class.subscribe(Dry::Monitor::Notifications.new(:bare_probe)) }.not_to raise_error
  end
end
