# frozen_string_literal: true

module NextStation
  module HanamiCLI
    # The note `hanami next_station install` adds to the instructions coding agents always read. A skill is only read
    # when the agent picks it, and until then `app/operation.rb` looks like the parent of every operation.
    # @api private
    module AgentNote
      # Written even when it does not exist: most agents read it.
      MAIN_FILE = 'AGENTS.md'
      # For the tools that read their own file instead, when the app has it.
      OTHER_FILES = %w[CLAUDE.md GEMINI.md].freeze

      # Delimit the note, so it can be found and replaced without touching the rest of the file.
      BLOCK = /<!-- next_station:start -->.*?<!-- next_station:end -->\n?/m

      module_function

      # @param namespace [String] The app's module.
      def text(namespace)
        <<~MARKDOWN
          <!-- next_station:start -->
          ## Operations

          The business operations of this app use the next_station gem, not dry-operation, whose names are similar:

          - Inherit from `#{namespace}::NextStationOperation` (or the slice's), never from `#{namespace}::Operation` or
            `Dry::Operation`.
          - Generate them with `bundle exec hanami next_station operation`, never with `hanami generate operation`.
          - List the steps in `process do ... end` as `step :name`. Do not write a `call` method.
          - If you add a column that users can fill in, also add it to the contract and to the saving step of the operations
            that write that table. A field missing there is lost without an error.
          - Read `.agents/skills/next-station/SKILL.md` before writing or changing one.
          <!-- next_station:end -->
        MARKDOWN
      end

      # @param content [String]
      # @return [Boolean] Whether the file has the note, or imports the main one (`@AGENTS.md`).
      def covered?(content) = content.match?(BLOCK) || content.include?("@#{MAIN_FILE}")

      # @param content [String] The file as it is.
      # @return [String] The file with the note, in the place of an older one or at the end. A file that imports the
      #   main one is left as it is.
      def add(content, namespace)
        note = text(namespace)
        return content.sub(BLOCK) { note } if content.match?(BLOCK)
        return content if covered?(content)
        return note if content.strip.empty?

        "#{content.chomp}\n\n#{note}"
      end
    end
  end
end
