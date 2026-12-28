# Translations

The locale of a call is `context[:locale]`, else the slice's i18n locale.

Leave `NextStation.config.i18n` off. It is for Rails and the global `I18n`: with it on, the messages of the contracts are
looked up in `I18n.load_path`, where Hanami puts none of the app's files.

## Contents

- [Messages of the errors](#messages-of-the-errors)
- [Messages of the contract](#messages-of-the-contract)
- [Add a language](#add-a-language)
- [Symbols in a rule](#symbols-in-a-rule)
- [The locale of a request](#the-locale-of-a-request)

## Messages of the errors

They can stay in the operation (`message en: "...", es: "..."`) or live in the slice's `config/i18n`, which wins over
them:

```yaml
# config/i18n/es.yml
es:
  next_station:
    errors:
      not_found: "No encontrado"                        # any operation
      bookshelf/operations/users/create_user:
        email_taken: "Ya existe una cuenta con %{email}"  # only this operation
```

## Messages of the contract

They live under `next_station_validations.errors`, in the same files. The gem brings `en` and `es`; any key the app writes
wins over them. The files are read when the contract is defined: restart the app after changing them.

## Add a language

For `pt`, for example:

1. Copy the whole `es:` block of `lib/next_station/config/errors.yml` in the gem (`bundle show next_station`) to
   `config/i18n/pt.yml`, with `pt:` as the first key, and translate it. A partial file is not enough: when one message of a
   call is missing, **all the details of that call** come in the default locale, without a warning.
2. Add `pt.next_station.errors.validation`, the message of the `:validation` error, and those of the app's own errors.
3. Make the specs fail when a translation is missing, in `spec/support/next_station.rb`:
   `NextStation.configure { |config| config.missing_translation = :raise }`.

## A spec that finds missing messages

Write it once, in `spec/error_messages_spec.rb`, with the locales of the app. It fails for every `error!` type that is not
declared or has no text:

```ruby
require "spec_helper"

RSpec.describe "Error messages" do
  before(:all) { Hanami.app.boot }

  it "has a text for every error" do
    expect(NextStation::Testing::MissingMessages.call(locales: %i[en es])).to be_empty
  end
end
```

## Symbols in a rule

A symbol in a `rule` is a key to translate, while a string is used as it is, in every locale: use symbols. The place depends on who fails:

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

Values for the message go after the symbol: `key.failure(:company_address, domain: "example.com")` fills `%{domain}`.

These keys must **always** exist in `en`, even if the app does not use it: dry-validation builds each message in `en` first,
and without it the call raises `Dry::Validation::MissingMessageError` instead of returning a `Failure`.

## The locale of a request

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
