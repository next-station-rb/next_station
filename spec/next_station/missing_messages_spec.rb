# frozen_string_literal: true

require 'next_station/testing/missing_messages'

module MissingMessagesProbe
  module SharedSteps
    def check_zone(state)
      error!(type: :zone_missing) unless state.params[:zone]
      state
    end
  end

  class Base < NextStation::Operation
    errors do
      error_type(:unauthorized) { message en: 'No', es: 'No' }
    end
  end

  class Sync < Base
    include SharedSteps

    errors do
      error_type(:not_ready) { message en: 'Not ready' }
    end

    process do
      step :check_zone
      step :sync
    end

    def sync(state)
      error!(type: :not_ready) if state.params[:wait]
      error!(type: :unauthorized, details: {})
      state
    end
  end
end

RSpec.describe NextStation::Testing::MissingMessages do
  def missing(**options)
    described_class.call(operations: [MissingMessagesProbe::Sync], **options).map(&:to_s)
  end

  it 'reports undeclared types, those of included steps too' do
    expect(missing).to eq(['MissingMessagesProbe::Sync: error!(type: :zone_missing) is not declared in `errors`'])
  end

  it 'reports the declared types without a message in one of the locales' do
    expect(missing(locales: %i[en es-MX])).to include(
      'MissingMessagesProbe::Sync: no es-MX message for :not_ready ' \
      '(next_station.errors.missing_messages_probe/sync.not_ready or next_station.errors.not_ready)'
    )
    expect(missing(locales: %i[en es-MX]).grep(/unauthorized|validation/)).to be_empty
  end

  it 'finds the texts of the i18n backend of the operation' do
    backend = Object.new
    def backend.default_locale = :en
    def backend.locale = :en
    def backend.available?(_locale) = true
    def backend.template(key, locale) = ('Sin listo' if locale == :es && key == 'next_station.errors.not_ready')
    MissingMessagesProbe::Sync.i18n_backend = backend

    expect(missing(locales: [:es]).grep(/not_ready/)).to be_empty
  ensure
    MissingMessagesProbe::Sync.remove_instance_variable(:@i18n_backend)
  end

  it 'refuses to pass with nothing loaded' do
    expect { described_class.call(operations: []) }.to raise_error(ArgumentError, /load the app/)
  end

  it 'checks every named operation by default' do
    expect(described_class.call.map(&:operation)).to include('MissingMessagesProbe::Sync')
  end
end
