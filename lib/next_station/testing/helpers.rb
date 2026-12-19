# frozen_string_literal: true

module NextStation
  module Testing
    # Example group helpers, included by `require "next_station/rspec"`.
    module Helpers
      # A fake of an operation, to inject where the real one would go: `deps:` for `depends`, or for an
      # operation Hanami's `Deps` injects. See {FakeOperation}.
      # @example
      #   create_user = fake_operation(Users::CreateUser).succeeding(user: user)
      #   Users::Register.call(params, deps: { create_user: create_user })
      # @param operation_class [Class]
      # @return [NextStation::Testing::FakeOperation]
      def fake_operation(operation_class)
        FakeOperation.for(operation_class).new
      end

      # Makes `operation_class.new` return a fake during the example, for code that names the class itself
      # (`call_operation(state, Users::CreateUser)` or `Users::CreateUser.call`). Injecting a
      # {#fake_operation} is preferable: this one needs rspec-mocks and replaces every use of the class.
      # @example
      #   stub_operation(Users::CreateUser).failing(:email_taken, msg_keys: { email: 'a@b.c' })
      # @param operation_class [Class]
      # @return [NextStation::Testing::FakeOperation]
      def stub_operation(operation_class)
        fake = fake_operation(operation_class)
        allow(operation_class).to receive(:new).and_return(fake)
        fake
      end
    end
  end
end
