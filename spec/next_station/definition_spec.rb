# frozen_string_literal: true

require 'spec_helper'

# What a call reads from its class is derived once and built again after any DSL change (see
# NextStation::Operation::Definition): these specs pin that a cached definition never hides a later change.
RSpec.describe NextStation::Operation::Definition do
  let(:parent_class) do
    Class.new(NextStation::Operation) do
      process { step :first }

      def first(state)
        state[:result] = [:first]
        state
      end
    end
  end
  let(:child_class) { Class.new(parent_class) }

  it 'is built once and reused while no operation changes' do
    child_class.call

    expect(child_class.definition).to be(child_class.definition)
  end

  it 'is frozen, so threads can share it' do
    definition = child_class.definition

    expect(definition).to be_frozen
    expect([definition.steps, definition.plugins, definition.dependencies, definition.error_definitions])
      .to all(be_frozen)
  end

  it 'sees a step the parent gains after the child was called' do
    expect(child_class.call.value).to eq([:first])

    parent_class.step :second
    parent_class.define_method(:second) do |state|
      state[:result] += [:second]
      state
    end

    expect(child_class.call.value).to eq(%i[first second])
  end

  it 'sees a dependency the parent declares after the child was called' do
    child_class.call
    parent_class.depends clock: :fake_clock

    expect(child_class.new.dependency(:clock)).to eq(:fake_clock)
  end

  it 'sees an error type and a rescue_from the parent declares after the child was called' do
    upstream_down = Class.new(StandardError)
    child_class.call
    parent_class.errors { error_type(:timeout) { message en: 'Timed out' } }
    parent_class.rescue_from(upstream_down, as: :timeout)
    parent_class.define_method(:first) { |_state| raise upstream_down }

    expect(child_class.call.error.message).to eq('Timed out')
  end

  it 'keeps the I18n scopes of named classes only: an anonymous class may be named later' do
    stub_const('Billing::ChargeCard', Class.new(NextStation::Operation))

    expect(Billing::ChargeCard.definition.scopes).to eq(['billing/charge_card'])
    expect(parent_class.definition.scopes).to be_nil
  end

  it 'leaves the public readers returning fresh objects' do
    child_class.definition

    expect(child_class.steps).not_to be_frozen
    expect(child_class.dependencies).not_to be_frozen
    expect(child_class.error_definitions).not_to be_frozen
  end
end
