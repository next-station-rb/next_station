# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'

# The README and the skill for coding agents tell where these messages go.
RSpec.describe 'Messages of a contract given as a symbol' do
  def translations(content)
    Tempfile.create(['messages', '.yml']) do |file|
      file.write(content)
      file.flush
      yield file.path
    end
  end

  def details(content, params, locale)
    translations(content) do |path|
      operation = Class.new(NextStation::Operation) do
        validate_with do
          config.messages.load_paths += [path]
          params do
            optional(:id).filled(:integer)
            optional(:code).filled(:integer)
          end
          rule { base.failure(:at_least_one) if values.to_h.empty? }
          rule(:id) { key.failure(:odd) if key? && value.even? }
          rule(:code) { key.failure(:odd) if key? && value.even? }
        end
        process { step :validation }
      end
      operation.call(params, { locale: locale }).error.details
    end
  end

  let(:spanish) do
    <<~YAML
      es:
        next_station_validations:
          errors:
            odd: "debe ser impar"
            rules:
              at_least_one: "manda un campo"
              id:
                odd: "debe ser un id impar"
    YAML
  end
  let(:both) { spanish + spanish.sub('es:', 'en:').gsub('debe', 'must').gsub('manda un campo', 'send a field') }

  it 'takes the one of base.failure from errors.rules' do
    expect(details(both, {}, :es)).to eq(nil => ['manda un campo'])
    expect(details(both, {}, :en)).to eq(nil => ['send a field'])
  end

  it 'takes the one of key.failure from errors, or from the rules of its param' do
    expect(details(both, { id: 2, code: 2 }, :es)).to eq(id: ['debe ser un id impar'], code: ['debe ser impar'])
  end

  it 'raises when English lacks it, even for another locale' do
    expect { details(spanish, {}, :es) }.to raise_error(Dry::Validation::MissingMessageError, /at_least_one/)
  end
end
