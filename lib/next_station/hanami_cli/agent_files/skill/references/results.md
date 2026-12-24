# Shape of the results

## Contents

- [Result shape](#result-shape)
- [Types](#types)
- [Operations that share a result](#operations-that-share-a-result)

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

1. The errors they share, such as `:not_found`, go in a class that the base operation uses: see [Errors](operations.md#errors) and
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
