# frozen_string_literal: true

require 'spec_helper'
require 'bigdecimal'
require 'date'

RSpec.describe NextStation::Types do
  # The README and the skill for coding agents list these types of dry-types.
  {
    String: 'text', Integer: 1, Float: 1.5, Decimal: BigDecimal('1.5'), Bool: false, Date: Date.new(2026, 1, 2),
    Time: Time.at(0), DateTime: DateTime.new(2026, 1, 2), Symbol: :open, Hash: { a: 1 }, Any: nil
  }.each do |name, value|
    it "has #{name}, which keeps a valid value" do
      expect(described_class.const_get(name)[value]).to eq(value)
    end
  end

  it 'does not convert the values' do
    expect { described_class::Bool['true'] }.to raise_error(Dry::Types::ConstraintError)
    expect { described_class::Time['2026-01-02'] }.to raise_error(Dry::Types::ConstraintError)
    expect { described_class::Time[DateTime.now] }.to raise_error(Dry::Types::ConstraintError)
  end

  it 'cleans the text with its own types' do
    expect(described_class::StrippedString[' text ']).to eq('text')
    expect(described_class::Email[' Ana@Example.com ']).to eq('ana@example.com')
    expect { described_class::Email['ana'] }.to raise_error(Dry::Types::ConstraintError)
  end
end
