# Writing operations

## Contents

- [State and results](#state-and-results)
- [Contract and result shape](#contract-and-result-shape)
- [Errors](#errors)
- [Expected exceptions](#expected-exceptions)
- [Flow control](#flow-control)
- [Dependencies](#dependencies)
- [Nested operations](#nested-operations)
- [Transactions and after_commit](#transactions-and-after_commit)
- [Logging](#logging)

## State and results

A call builds one `state` and hands it to each step:

- `state.params`: the input, coerced and filtered once `step :validation` ran.
- `state.context`: read only data of the caller (`current_user`, `locale`), shared with nested operations.
- `state[:key]`: what a step leaves for the next ones.

`call(params, context)` returns a result with `success?`, `failure?`, `value` and `error` (`type`, `message`, `details`,
`help_url`). Pass the params in braces when there is a context: `CreateUser.call({ email: "a@b.c" }, { locale: :es })`.

## Contract and result shape

The short version, enough for a simple operation:

```ruby
validate_with do
  params do
    required(:title).filled(:string)
    optional(:due_on).maybe(:date)
  end
end

process do
  step :validation # runs the contract
  step :persist
end

result_at :todo

result_schema do
  attribute :id, NextStation::Types::Integer
  attribute :title, NextStation::Types::String
  attribute :due_on, NextStation::Types::Date.optional
end
```

- Invalid params end in a `Failure` of type `:validation`, with the messages in `details`. For a `rule`, its translated
  messages or a shared contract, read [contracts.md](contracts.md).
- A value with another shape raises `NextStation::ResultShapeError` when it is read. For the other types, your own, lists or a
  shape several operations share, read [results.md](results.md).

## Errors

```ruby
errors do
  error_type :email_taken do
    message en: "Email %{email} is taken", es: "El correo %{email} ya existe"
    help_url "https://example.com/support/email-taken"
  end
end
```

```ruby
error!(type: :email_taken, msg_keys: { email: email }, details: { field: :email })
```

A message in the default locale is required, unless it lives in `config/i18n`. Errors shared by several operations go
in a class, and an operation may still add or override types:

```ruby
# app/errors/common_errors.rb
# auto_register: false
# frozen_string_literal: true

module Bookshelf
  module Errors
    class CommonErrors < NextStation::Errors
      error_type :not_found do
        message en: "Resource not found", es: "Recurso no encontrado"
      end
    end
  end
end
```

```ruby
errors Bookshelf::Errors::CommonErrors
```

## Expected exceptions

`rescue_from` turns an exception you expect into a declared error. The message can use the params:

```ruby
rescue_from ROM::SQL::UniqueConstraintError, as: :email_taken
```

Anything else is a bug and propagates. Never write `rescue => e` followed by `error!`.

## Flow control

```ruby
process do
  step :validation
  step :fetch_rates,
       retry_if: ->(_state, exception) { exception.is_a?(Timeout::Error) },
       attempts: 3,
       delay: 1
  branch ->(state) { state.params[:is_admin] } do
    step :grant_admin_role
  end
  step :notify, skip_if: ->(state) { state.params[:do_not_contact] }
end
```

The retry delay blocks the thread, so keep it short in a web request.

## Dependencies

```ruby
include Deps["repos.user_repo", "mailers.welcome"] # components of the container, read as methods
depends clock: -> { Time }                         # plain objects, read with dependency(:clock)
```

Do not use them by name in a step (`Mailer.new`, `FindUser.call(...)`, `Hanami.app["repos.user_repo"]`): a spec could not
replace them. Value objects are fine.

`deps:` overrides both: `CreateUser.new(deps: { user_repo: fake, clock: fake_clock })`.

## Nested operations

```ruby
include Deps["operations.users.create_user"]

def register(state)
  call_operation(state, create_user,
                 with_params: ->(current) { { email: current.params[:email] } },
                 store_result_in_key: :user)
end
```

- `call_operation` returns the state, so it can be the last line of the step.
- When the child fails, the parent fails with the same error. Declare the same error type in the parent to reword it.
- To go on after a failure, pass `on_failure: :method_name`; the method takes `(state, error)` and returns the state.
- The child does not receive the parent's dependencies. Inject the operation, as above, so specs can replace it.

## Transactions and after_commit

```ruby
process do
  step :validation
  transaction do
    step :create_user
    step :create_profile
  end
  step :build_response
end

after_commit :send_welcome_email

def send_welcome_email(state)
  welcome.deliver(to: state[:user][:email])
end
```

- `error!` or an exception inside the block rolls it back. Do not raise `Sequel::Rollback` or open a transaction by hand.
- Keep slow calls (HTTP, email) out of the block.
- `after_commit` runs once the outermost transaction commits, and never after a `Failure`. It cannot change the result.

## Logging

```ruby
publish_log(state, :info, "User created", user_id: state[:user][:id])
```

The line carries the operation, the step and the call id, and goes to the Hanami logger. Levels: `:debug`, `:info`,
`:warn`, `:error`, `:fatal`. NextStation already logs when an operation starts, stops, retries or raises.
