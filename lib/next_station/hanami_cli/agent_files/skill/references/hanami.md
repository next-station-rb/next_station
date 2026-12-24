# Setup, generators, slices and actions

## Contents

- [Install](#install)
- [Generate an operation](#generate-an-operation)
- [Slices](#slices)
- [Actions](#actions)
- [Translations](#translations)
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
  `NoMethodError`, which hides this kind of mistake.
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

## Translations

The locale of a call is `context[:locale]`, else the slice's i18n locale. Messages can stay in the operation
(`message en: "...", es: "..."`) or live in the slice's `config/i18n`, which wins over them:

```yaml
# config/i18n/es.yml
es:
  next_station:
    errors:
      not_found: "No encontrado"                        # any operation
      bookshelf/operations/users/create_user:
        email_taken: "Ya existe una cuenta con %{email}"  # only this operation
```

Leave `NextStation.config.i18n` off. It is for Rails and the global `I18n`: with it on, the messages of the contracts are
looked up in `I18n.load_path`, where Hanami puts none of the app's files.

### The locale of a request

`Hanami::Action::Request` has no `headers`: read the Rack env. Accept only the locales the app has, and pass the result in
the context:

```ruby
LOCALES = %w[en es pt].freeze

def handle(request, response)
  render_result response, create_user.call(request.params[:user], { locale: locale_of(request) }), status: :created
end

private

def locale_of(request)
  asked = request.env["HTTP_ACCEPT_LANGUAGE"].to_s.split(",").filter_map { |tag| tag[/[a-z]{2}/i]&.downcase }
  (asked & LOCALES).first || "en"
end
```

### Messages of the contract

They live under `next_station_validations.errors`, in the same files. The gem brings `en` and `es`; any key the app writes
wins over them.

**To add a language**, `pt` for example:

1. Copy the whole `es:` block of `lib/next_station/config/errors.yml` in the gem (`bundle show next_station`) to
   `config/i18n/pt.yml`, with `pt:` as the first key, and translate it. A partial file is not enough: when one message of a
   call is missing, **all the details of that call** come in the default locale, without a warning.
2. Add `pt.next_station.errors.validation`, the message of the `:validation` error, and those of the app's own errors.
3. Make the specs fail when a translation is missing, in `spec/support/next_station.rb`:
   `NextStation.configure { |config| config.missing_translation = :raise }`.

**A symbol in a `rule`** is a key to translate, while a string is used as it is. The place depends on who fails:

```yaml
# config/i18n/en.yml, and the same keys in every other language
en:
  next_station_validations:
    errors:
      odd_id: "must be odd"                    # key.failure(:odd_id), in any rule
      rules:
        at_least_one: "send at least one field"  # base.failure(:at_least_one)
        id:
          odd_id: "must be an odd id"          # key.failure(:odd_id), only for the param id
```

These keys must **always** exist in `en`, even if the app does not use it: dry-validation builds each message in `en` first,
and without it the call raises `Dry::Validation::MissingMessageError` instead of returning a `Failure`.

The files are read when the contract is defined: restart the app after changing them.

## RuboCop

The install command enables four cops: the order of the macros, macros declared twice, `puts` or a logger instead of
`publish_log`, and operations that inherit from dry-operation by mistake.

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

In an app that uses dry-operation on purpose, turn its cop off:

```yaml
NextStation/DryOperationParent:
  Enabled: false
```
