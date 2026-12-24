# Writing contracts

## Contents

- [Declare a contract](#declare-a-contract)
- [Rules of a contract](#rules-of-a-contract)

## Declare a contract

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

A param can also take a type, `filled(NextStation::Types::Email)`: see [Types](results.md#types).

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
