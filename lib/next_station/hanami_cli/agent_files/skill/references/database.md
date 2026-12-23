# Relations and repos

Operations never build queries: they call a repo, injected with `Deps`. Relations hold the queries, repos are their
public face, and the transaction belongs to the operation.

The schema may have another owner: a person, another skill or another app. Create or change migrations, relations and
repos only when the task asks for it. Otherwise read them, and report what is missing.

## Contents

- [Generate](#generate)
- [Repo](#repo)
- [Repo spec](#repo-spec)
- [Spec of a new column](#spec-of-a-new-column)

## Generate

When the schema is part of the task:

```bash
bundle exec hanami generate migration create_users
bundle exec hanami generate relation users
bundle exec hanami generate repo user
bundle exec hanami db migrate
HANAMI_ENV=test bundle exec hanami db prepare
```

```ruby
# config/db/migrate/20260101000000_create_users.rb
# frozen_string_literal: true

ROM::SQL.migration do
  change do
    create_table :users do
      primary_key :id
      column :email, String, null: false, unique: true
    end
  end
end
```

```ruby
# app/relations/users.rb
# frozen_string_literal: true

module Bookshelf
  module Relations
    class Users < Bookshelf::DB::Relation
      schema :users, infer: true
    end
  end
end
```

## Repo

```ruby
# app/repos/user_repo.rb
# frozen_string_literal: true

module Bookshelf
  module Repos
    class UserRepo < Bookshelf::DB::Repo
      def find(id) = users.by_pk(id).one
      def by_email(email) = users.where(email: email).one
      def create(attributes) = users.changeset(:create, attributes).commit
      def update(id, attributes) = users.by_pk(id).changeset(:update, attributes).commit
      def delete(id) = users.by_pk(id).command(:delete).call
    end
  end
end
```

- `one` returns nil when nothing matches, so the operation decides whether that is a `:not_found` error.
- Return data, not a relation, so queries do not leak out of the repo.
- A unique index is the only safe guard against two inserts at once. Its exception is `ROM::SQL::UniqueConstraintError`:
  declare it in the operation with `rescue_from`.

## Repo spec

```ruby
# spec/repos/user_repo_spec.rb
# frozen_string_literal: true

RSpec.describe Bookshelf::Repos::UserRepo, :db do
  subject(:repo) { Hanami.app["repos.user_repo"] }

  it "finds a user by email" do
    repo.create(email: "ana@example.com")

    expect(repo.by_email("ana@example.com").email).to eq("ana@example.com")
    expect(repo.by_email("other@example.com")).to be_nil
  end
end
```

The components of a slice are not in the app's container: `Hanami.app["repos.ban_repo"]` raises
`key not found: "repos.ban_repo"`. Ask the slice, `Admin::Slice["repos.ban_repo"]`.

## Spec of a new column

ROM drops the attributes that have no column, without an error. When the column exists, save a value and read it back from
the real database. The spec fails if the column is missing or has another name:

```ruby
it "stores the phone" do
  repo.create(email: "ana@example.com", phone: "5512345678")

  expect(repo.by_email("ana@example.com").phone).to eq("5512345678")
end
```
