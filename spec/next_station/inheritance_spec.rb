# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Operation inheritance' do
  let(:parent_class) do
    Class.new(NextStation::Operation) do
      process do
        step :first
      end

      def first(state)
        state[:trail] = [:first]
        state[:result] = state[:trail]
        state
      end

      def last(state)
        state[:trail] << :last
        state
      end

      def before(state)
        state[:trail] = [:before]
        state
      end

      def after(state)
        state[:trail] << :after
        state[:result] = state[:trail]
        state
      end
    end
  end

  describe 'steps' do
    it 'appends class level steps to the parent steps' do
      child = Class.new(parent_class) { step :last }

      expect(child.steps.map(&:name)).to eq(%i[first last])
      expect(child.call.value).to eq(%i[first last])
      expect(parent_class.steps.map(&:name)).to eq(%i[first])
    end

    it 'appends class level branches to the parent steps' do
      child = Class.new(parent_class) do
        branch(->(state) { state.params[:extra] }) { step :last }
      end

      expect(child.call(extra: true).value).to eq(%i[first last])
      expect(child.call(extra: false).value).to eq(%i[first])
    end

    it 'replaces the parent steps with a process block' do
      child = Class.new(parent_class) do
        process { step :before }
        def before(state)
          state[:result] = :replaced
          state
        end
      end

      expect(child.steps.map(&:name)).to eq(%i[before])
      expect(child.call.value).to eq(:replaced)
    end

    it 'runs the parent steps where process calls parent_steps' do
      child = Class.new(parent_class) do
        process do
          step :before
          parent_steps
          step :after
        end

        def first(state)
          state[:trail] << :first
          state
        end
      end

      expect(child.call.value).to eq(%i[before first after])
      expect(child.has_step?(:first)).to be(true)
    end

    it 'sees steps the parent gains after the subclass was defined' do
      child = Class.new(parent_class) { step :last }
      parent_class.step :after

      expect(child.steps.map(&:name)).to eq(%i[first after last])
    end

    it 'raises when process comes after class level steps, which it would discard' do
      expect do
        Class.new(parent_class) do
          step :last
          process { step :first }
        end
      end.to raise_error(ArgumentError, /called `step` or `branch` before `process`/)
    end

    it 'raises when parent_steps is used below the top level of process' do
      expect do
        Class.new(parent_class) do
          process { branch(->(_state) { true }) { parent_steps } }
        end
      end.to raise_error(ArgumentError, /top level of process/)
    end
  end

  describe 'plugins' do
    let(:starts) { [] }
    let(:plugin) do
      calls = starts
      Module.new do
        define_singleton_method(:on_operation_start) { |operation, _state| calls << operation.class }

        const_set(:DSL, Module.new do
          def audited(&block)
            add_child(NextStation::Operation::Node.new(:wrapper, nil, { handler: :run_audited }, &block))
          end
        end)

        const_set(:InstanceMethods, Module.new do
          def run_audited(node, state)
            state[:audited] = true
            execute_nodes(node.children, state)
          end
        end)
      end
    end

    before { NextStation::Plugins.register(:audit_spec, plugin) }

    let(:audited_parent) do
      Class.new(NextStation::Operation) do
        plugin :audit_spec
        process { audited { step :work } }
        def work(state)
          state[:result] = state[:audited]
          state
        end
      end
    end

    it 'loads a plugin once when a subclass enables it again' do
      child = Class.new(audited_parent) { plugin :audit_spec }

      child.call
      expect(child.loaded_plugins.count(plugin)).to eq(1)
      expect(starts).to eq([child])
    end

    it 'offers the plugin DSL to the operation that enables it and to its subclasses' do
      child = Class.new(audited_parent) do
        process { audited { step :work } }
      end

      expect(audited_parent.call.value).to be(true)
      expect(child.call.value).to be(true)
    end

    it 'keeps the plugin DSL out of operations without the plugin' do
      audited_parent

      expect do
        Class.new(NextStation::Operation) { process { audited { step :work } } }
      end.to raise_error(NoMethodError, /enable it with `plugin`/)
    end

    it 'sees a plugin the parent enables after the subclass was defined' do
      parent = Class.new(NextStation::Operation)
      child = Class.new(parent)
      child.loaded_plugins
      parent.plugin :audit_spec

      expect(child.loaded_plugins).to eq([plugin])
    end
  end

  describe 'dependencies' do
    it 'sees dependencies the parent declares after the subclass declared its own' do
      parent = Class.new(NextStation::Operation) { depends a: 1 }
      child = Class.new(parent) { depends b: 2 }
      parent.depends c: 3

      expect(child.dependencies).to eq(a: 1, b: 2, c: 3)
    end

    it 'lets the subclass override a parent dependency' do
      parent = Class.new(NextStation::Operation) { depends repo: :parent_repo }
      child = Class.new(parent) { depends repo: :child_repo }

      expect(child.dependencies).to eq(repo: :child_repo)
      expect(parent.dependencies).to eq(repo: :parent_repo)
    end
  end

  describe 'after_commit' do
    it 'runs a callback declared again in a subclass once' do
      calls = []
      parent = Class.new(NextStation::Operation) do
        process { step :work }
        after_commit :notify
        define_method(:notify) { |_state| calls << :notify }
        def work(state)
          state[:result] = true
          state
        end
      end
      child = Class.new(parent) { after_commit :notify }

      child.call
      expect(child.after_commit_callbacks).to eq(%i[notify])
      expect(calls).to eq(%i[notify])
    end
  end

  describe 'validate_with' do
    it 'uses the new contract when validate_with is called again after a call' do
      operation = Class.new(NextStation::Operation) do
        validate_with { params { required(:name).filled(:string) } }
        process { step :validation }
      end
      expect(operation.call(name: '')).to be_failure

      operation.validate_with { params { required(:email).filled(:string) } }
      expect(operation.call(name: 'Ana').error.details).to eq(email: ['is missing'])
    end
  end
end
