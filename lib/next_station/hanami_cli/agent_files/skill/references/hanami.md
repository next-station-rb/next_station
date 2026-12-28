# Setup, generators, slices and actions

## Contents

- [Install](#install)
- [Generate an operation](#generate-an-operation)
- [Slices](#slices)
- [Actions](#actions)
- [RuboCop](#rubocop)

## Install

```ruby
# Gemfile: the hanami CLI loads the :cli group only
gem "next_station", group: [:default, :cli]
```

```bash
bundle install
bundle exec hanami next_station install
```

It requires the gem in `config/app.rb`, writes `app/next_station_operation.rb`, includes `NextStation::Action` in
`app/action.rb`, enables the cops in `.rubocop.yml`, requires the RSpec helpers, and writes this skill
and a note in `AGENTS.md`. Running it again
changes nothing. Options: `--skip-action`, `--skip-rubocop`, `--skip-rspec`, `--skip-agents`, `--agents`,
`--update-agents` and `--slice`.

What every operation shares goes in the base class:

```ruby
# auto_register: false
# frozen_string_literal: true

module Bookshelf
  # The parent of the operations: plugins, dependencies, errors and rescue_from shared by all of them.
  class NextStationOperation < NextStation::Operation
    errors Bookshelf::Errors::CommonErrors
  end
end
```

## Generate an operation

```bash
bundle exec hanami next_station operation KEY [name:type ...] [options]
```

The key is relative to `app/`, or to the slice with `--slice`, and should start with `operations.`.

| Command | Creates |
|---|---|
| `operations.users.create_user email:string age:integer` | A contract with two params and one step, `create_user` |
| `operations.users.create_user email --steps=find_account,persist` | Two steps, in that order |
| `operations.orders.place sku:string --steps=reserve,charge --transaction` | The steps inside `transaction do ... end` |
| `operations.bans.ban_user user_id:integer --slice=admin` | `slices/admin/operations/bans/ban_user.rb` and its spec |
| `operations.reports.rebuild --steps=rebuild_all` | No params, so no contract |

- Types: `string` (default), `text`, `integer`, `float`, `decimal`, `boolean`, `date`, `datetime`, `time`, `array`,
  `hash`. Every param is `required(...).filled(...)`; edit the contract for optional params or predicates.
- `--parent=CLASS` picks another parent, `--skip-tests` skips the spec and `--force` overwrites existing files.
- A step cannot take the name of a method of the operation (`call`, `send`, `validation`...). An operation whose own
  name clashes needs `--steps`.

The spec goes to `spec/operations/...`, or `spec/slices/admin/operations/...` for a slice.

## Slices

```bash
bundle exec hanami next_station install --slice=admin
```

It writes `slices/admin/next_station_operation.rb` (`Admin::NextStationOperation`, a child of the app's one). An
operation uses the i18n, the database and the container of the slice it lives in, with nothing to configure. In a slice
without a database, `transaction` raises `NextStation::TransactionError`.

Each slice has its own container. In the specs and the console, its components come from `Admin::Slice`, with keys relative
to the slice: `Admin::Slice["repos.ban_repo"]`. `Hanami.app["repos.ban_repo"]` raises `key not found`.

## Actions

Operations under `app/operations` are components, so an action injects them with `Deps`. The operation's contract
validates the params, so the action needs no `params` block.

```ruby
# app/actions/users/create.rb
# frozen_string_literal: true

module Bookshelf
  module Actions
    module Users
      class Create < Bookshelf::Action
        include Deps["operations.users.create_user"]

        config.formats.accept :json
        error_status email_taken: :conflict

        def handle(request, response)
          render_result response, create_user.call(request.params[:user]), status: :created
        end
      end
    end
  end
end
```

- Hanami parses a JSON body only when the action accepts that format. Without `config.formats.accept :json` the body is
  ignored in silence, and the contract answers `is missing` for params the client did send. Actions inherit it, so an app
  or a slice that only speaks JSON can set it once in its `action.rb`; requests for other formats then get a 406.
- A `Success` renders its value as JSON. A block serializes it first:
  `render_result(response, result) { |user| { id: user[:id] } }`.
- A `Failure` renders `{ "error": { "type", "message", "details" } }` with the status that `error_status` maps to its
  type, or 422. Statuses shared by several actions go in `app/action.rb`.
- The request has no `headers` method: read them with `request.env["HTTP_ACCEPT_LANGUAGE"]`, and do not rescue
  `NoMethodError`, which hides this kind of mistake. To answer in the client's language, see
  [The locale of a request](translations.md#the-locale-of-a-request).
- When the client leaves the `user` key out, the operation gets nil and fails its validation, as with no params.
- Test it with an [action spec](testing.md#action-spec) or a [request spec](testing.md#request-spec).
- Pass who is calling in the context, not in the params:
  `create_user.call(params, { current_user: user })`, read as `state.context[:current_user]`.

For HTML or redirects, match on the result. `Success` and `Failure` are NextStation's here, as long as
`include NextStation::Action` stays below `include Dry::Monads[:result]` in `app/action.rb`:

```ruby
def handle(request, response)
  case create_user.call(request.params[:user])
  in Success(value:)
    response.redirect_to "/users/#{value[:id]}"
  in Failure(type: :validation, details:)
    response.status = :unprocessable_content
    response.render view, errors: details
  in Failure(error:)
    render_failure(response, error)
  end
end
```

## RuboCop

The install command enables the cops: the order of the macros, macros declared twice, `puts` or a logger instead of
`publish_log`, dependencies used by name in a step, step names taken by NextStation (`call`, `validation`...), `def call`,
steps without a method, and operations that do not inherit from `NextStationOperation`.
`NextStation/UndefinedStep` cannot see the steps of the base class: list them in its `AllowedSteps`.

`NextStation/HardcodedDependency` flags `Mailer.new`, `FindUser.call` and `Hanami.app["..."]` inside a step. Fix it by
[declaring the dependency](operations.md#dependencies). Only when the class is a value object, such as `Money`, add it to
`AllowedClasses`; do not disable the cop.

They check the subclasses of `NextStationOperation` in any namespace, and those of other operations when they declare
steps. A subclass that only overrides methods is not checked: add its parent, together with the defaults, since the list
replaces them:

```yaml
# .rubocop.yml
NextStation/PublishLog:
  BaseClasses:
    - NextStation::Operation
    - NextStationOperation
    - Bookshelf::Operations::Users::CreateUser
```

In an app that uses dry-operation on purpose, turn these off:

```yaml
NextStation/DryOperationParent:
  Enabled: false
NextStation/OperationBaseClass:
  Enabled: false
```
