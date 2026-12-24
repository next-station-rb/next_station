# Writing operations

## Contents

- [State and results](#state-and-results)
- [Contracts](#contracts)
- [Rules of a contract](#rules-of-a-contract)
- [Errors](#errors)
- [Expected exceptions](#expected-exceptions)
- [Flow control](#flow-control)
- [Dependencies](#dependencies)
- [Nested operations](#nested-operations)
- [Transactions and after_commit](#transactions-and-after_commit)
- [Result shape](#result-shape)
- [Types](#types)
- [Operations that share a result](#operations-that-share-a-result)
- [Logging](#logging)

## State and results

A call builds one `state` and hands it to each step:

- `state.params`: the input, coerced and filtered once `step :validation` ran.
- `state.context`: read only data of the caller (`current_user`, `locale`), shared with nested operations.
- `state[:key]`: what a step leaves for the next ones.

`call(params, context)` returns a result with `success?`, `failure?`, `value` and `error` (`type`, `message`, `details`,
`help_url`). Pass the params in braces when there is a context: `CreateUser.call({ email: "a@b.c" }, { locale: :es })`.

## Contracts

Inline, in the operation that uses it:

```ruby
validate_with do
  params do
    required(:email).filled(:string, format?: /@/)
    required(:age).filled(:integer, gteq?: 18)
    optional(:nickname).maybe(:string)
  end

  rule(:email) do
    key.failure(:company_address) unless value.end_with?("@example.com")
  end
end
```

The messages of the predicates (`filled`, `gteq?`...) are already translated. The one of a `rule` is a symbol, with its text
in **every** language of the app:

```yaml
# config/i18n/en.yml
en:
  next_station_validations:
    errors:
      company_address: "must be a company address"
```

```yaml
# config/i18n/es.yml
es:
  next_station_validations:
    errors:
      company_address: "debe ser un correo de la empresa"
```

Do not write the text in the rule: `key.failure("must be a company address")` answers in English to everyone. Always define
the key in `en`, or the call raises. See [Symbols in a rule](translations.md#symbols-in-a-rule).

Shared by several operations, as a class in `app/contracts/` that inherits from `NextStation::Contract` (not from
`Dry::Validation::Contract`, which would lose the translated messages):

```ruby
# app/contracts/users/address_contract.rb
# auto_register: false
# frozen_string_literal: true

module Bookshelf
  module Contracts
    module Users
      class AddressContract < NextStation::Contract
        params do
          required(:city).filled(:string)
        end
      end
    end
  end
end
```

```ruby
validate_with Bookshelf::Contracts::Users::AddressContract
```

Invalid params end in a `Failure` of type `:validation`, whose `details` are `{ email: ["must be filled"] }`. Keep checks
that need the database in a step that calls `error!`, not in the contract.

Params the contract does not declare are dropped, with a warning in the log in development and test. When one is dropped
on purpose, silence it with `config.ignored_dropped_params += [:tracking_id]` in `NextStation.configure`; do not add it to
the contract only to avoid the warning.

## Rules of a contract

A `rule` with keys runs only when those params passed their checks. A `rule` without keys **always** runs, even when the
params are missing or invalid:

```ruby
rule(:from, :to) do
  key(:to).failure(:must_be_after_from) if values[:to] < values[:from]
end

rule(:nickname) do # an optional param: without `key?`, value is nil when the client leaves it out
  key.failure(:reserved) if key? && value == "admin"
end

rule do
  base.failure(:at_least_one) if values.to_h.except(:id).empty?
end
```

- `value`: the param of the rule, the first one when it has several. `key?`: whether the client sent it.
- `values`: all the declared params, coerced. `values[:from]`, `values.key?(:from)`, `values[:address, :city]` for nested
  ones, and `values.to_h` for any Hash method.
- To compare params, name them, as `rule(:from, :to)` does. In a `rule` without keys, `values[:to] < values[:from]` raises
  when one is missing or has a wrong type, and the call ends in an exception instead of a `Failure`.

`key` and `base` decide where the message goes:

| In the rule | In `details` |
|---|---|
| `rule(:to) { key.failure(:late) }` | `{ to: ["..."] }` |
| `rule(:from, :to) { key.failure(:late) }` | `{ from: ["..."] }`, the first one |
| `rule(:from, :to) { key(:to).failure(:late) }` | `{ to: ["..."] }` |
| `rule { base.failure(:at_least_one) }` | `{ nil => ["..."] }`, which is `{ "": ["..."] }` in the JSON of the response |

The empty key is not a bug: dry-validation puts there the errors that belong to no param. Prefer `key(:to)`, so the client
knows which field to mark, and leave `base` for the errors of the whole input. To give those a name in the responses,
override `error_body` in `app/action.rb`:

```ruby
private

def error_body(error)
  body = super
  return body unless error.type == :validation

  { **body, details: error.details.transform_keys { |key| key || :base } }
end
```

The text of `base.failure` goes in another place of the YAML, under `errors.rules`: see
[Symbols in a rule](translations.md#symbols-in-a-rule).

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

## Result shape

The value is `state[:result]`, or the key given to `result_at`. `result_schema` checks its shape and returns a struct:

```ruby
result_at :user

result_schema do
  attribute :id, NextStation::Types::Integer
  attribute :email, NextStation::Types::String
end
```

The types it can use, and how to write your own, are in [Types](#types).

The schema is checked when `value` is read, not when the operation ends, so a wrong type raises
`NextStation::ResultShapeError` in the caller. [Read it in the spec](testing.md#spec-of-the-result).

Return plain data (a Hash) rather than a repo struct when an action renders it as JSON.

## Types

`NextStation::Types` holds **all the types of dry-types**, plus the ones the gem adds. The usual ones of dry-types:

| Value | Type |
|---|---|
| Text, a uuid | `NextStation::Types::String` |
| Numbers | `NextStation::Types::Integer`, `Float`, `Decimal` (a `BigDecimal`) |
| `true` or `false` | `NextStation::Types::Bool` (not `Boolean`) |
| Dates | `NextStation::Types::Date`, `Time` (what ROM returns for a timestamp), `DateTime` |
| Others | `NextStation::Types::Symbol`, `Hash`, `Any` |
| A list | `NextStation::Types::Array.of(NextStation::Types::String)` |
| One of a few values | `NextStation::Types::String.enum("open", "done")` |

```ruby
result_schema do
  attribute :done, NextStation::Types::Bool
  attribute :created_at, NextStation::Types::Time
  attribute :due_on, NextStation::Types::Date.optional # the key is there, its value may be nil
  attribute? :notes, NextStation::Types::String        # the key may be missing
end
```

They are strict: they check the value and do not convert it, so `"true"` is not a `Bool` nor a `DateTime` a `Time`. In a
contract use the symbols instead, `filled(:bool)`, `filled(:time)`, which do convert what the client sends.

The gem adds types for common cases, such as `NextStation::Types::Email`, and new versions may bring more. Before writing
your own, see the ones of the installed version, each with a comment on what it does:

```bash
cat "$(bundle show next_station)/lib/next_station/types.rb"
```

To list all the names, dry-types included, or to see what a type accepts:

```bash
bundle exec ruby -e 'require "next_station"; puts NextStation::Types.constants.sort'
bundle exec ruby -e 'require "next_station"; p NextStation::Types::Bool["true"]' # raises when it does not
```

**Types of the app.** Hanami creates `lib/bookshelf/types.rb` for them. Look there too before writing one, and add
there those that several classes use, never to `NextStation::Types`:

```ruby
# lib/bookshelf/types.rb
# frozen_string_literal: true

require "dry/types"

module Bookshelf
  Types = Dry.Types(default: :strict)

  module Types
    Status = String.enum("open", "done")
    Slug = String.constructor { |value| value.strip.downcase }.constrained(format: /\A[a-z0-9-]+\z/)
  end
end
```

They work in a schema and in a contract, also from a slice:

```ruby
attribute :status, Bookshelf::Types::Status       # in result_schema
required(:slug).filled(Bookshelf::Types::Slug)    # in validate_with
```

## Operations that share a result

For a set such as find, list, create and update, write the shared parts once and generate each operation:

1. The errors they share, such as `:not_found`, go in a class that the base operation uses: see [Errors](#errors) and
   [the base class](hanami.md#install). Then every operation can call `error!(type: :not_found)`.
2. The shape goes in a struct:

   ```ruby
   # app/results/todo.rb
   # auto_register: false
   # frozen_string_literal: true

   require "dry/struct"

   module Bookshelf
     module Results
       # What the operations of todos return.
       class Todo < Dry::Struct
         attribute :id, NextStation::Types::Integer
         attribute :title, NextStation::Types::String
       end
     end
   end
   ```

3. Generate each one, `operations.todos.find_todo id:integer --steps=find`, and add the schema to those that return one
   record:

   ```ruby
   result_at :todo
   result_schema Bookshelf::Results::Todo
   ```

A schema describes a Hash, so a **list** cannot use it directly: it raises `NextStation::ResultShapeError`. Build each row
with the struct, which also leaves out the columns it does not declare. The `to_h` is needed for the JSON:

```ruby
def list(state)
  state[:todos] = todo_repo.all.map { |todo| Bookshelf::Results::Todo.new(todo.to_h).to_h }
  state
end
```

## Logging

```ruby
publish_log(state, :info, "User created", user_id: state[:user][:id])
```

The line carries the operation, the step and the call id, and goes to the Hanami logger. Levels: `:debug`, `:info`,
`:warn`, `:error`, `:fatal`. NextStation already logs when an operation starts, stops, retries or raises.
