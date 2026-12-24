# frozen_string_literal: true

require 'dry-types'

module NextStation
  # All the types of dry-types, in their strict form, plus the ones below.
  #
  # The skill for coding agents sends them to this file to see which types the gem adds: give each one a comment.
  module Types
    include Dry.Types

    # Text without the spaces around it.
    StrippedString = Types::String.constructor(&:strip)

    # An email, without the spaces around it and in lower case.
    Email = Types::String.constructor { |v| v.strip.downcase }.constrained(format: /\A[^@\s]+@[^@\s]+\z/)
  end
end
