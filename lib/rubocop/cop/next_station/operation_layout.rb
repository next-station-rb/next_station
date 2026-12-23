# frozen_string_literal: true

module RuboCop
  module Cop
    module NextStation
      # Keeps the class level DSL of an operation in a fixed order, so every operation reads the same way:
      # what it needs, what it accepts, how it fails, what it does, and what it returns.
      #
      # The default order is `plugin`, `depends`, `validate_with`, `errors`, `rescue_from`, `process`,
      # `after_commit` and `result_at`. Both the order (`ExpectedOrder`) and the macros of each group
      # (`Categories`) can be configured. Calls the cop does not know, such as `include` or a plugin's own
      # macro, are left where they are.
      #
      # Subclasses of `BaseClasses`, and classes that declare steps, are checked. The autocorrection moves each macro,
      # with the comments right above it, into the order expected.
      #
      # @example
      #   # bad
      #   class Users::SignUp < ApplicationOperation
      #     process do
      #       step :create_user
      #     end
      #
      #     depends repository: -> { UserRepository.new }
      #     result_at :user
      #     errors CommonErrors
      #   end
      #
      #   # good
      #   class Users::SignUp < ApplicationOperation
      #     depends repository: -> { UserRepository.new }
      #     errors CommonErrors
      #
      #     process do
      #       step :create_user
      #     end
      #
      #     result_at :user
      #   end
      class OperationLayout < Base
        include OperationClass
        extend AutoCorrector

        MSG = 'Operation macros are out of order: `%<current>s` should come before `%<previous>s`.'

        def on_class(node)
          return unless operation_class?(node)

          macros = ordered_macros(node)
          offense = first_misplaced(macros)
          return unless offense

          current, previous = offense
          message = format(MSG, current: current[:name], previous: previous[:name])
          add_offense(selector(current[:node]), message: message) do |corrector|
            reorder(corrector, macros)
          end
        end

        private

        # @return [Array<Hash>] the known macros, in source order, with the rank of their group.
        def ordered_macros(class_node)
          macro_calls(class_node).filter_map do |name, node|
            rank = rank_of(name)
            next unless rank

            { name: name, node: node, rank: rank }
          end
        end

        def first_misplaced(macros)
          highest = nil
          macros.each do |macro|
            return [macro, highest] if highest && macro[:rank] < highest[:rank]

            highest = macro if highest.nil? || macro[:rank] >= highest[:rank]
          end
          nil
        end

        # Sorts the macros by group; a stable sort keeps the source order of the macros in one group.
        # When only blank lines separate them, the block is rebuilt with one blank line between groups.
        # When other code sits between them, each macro takes the place of another and that code stays put.
        def reorder(corrector, macros)
          slots = macros.map { |macro| macro.merge(range: range_with_comments(macro[:node])) }
          sorted = stable_sort(slots)

          if contiguous?(slots)
            rebuild_block(corrector, slots, sorted)
          else
            slots.zip(sorted) { |slot, macro| corrector.replace(slot[:range], macro[:range].source) }
          end
        end

        def rebuild_block(corrector, slots, sorted)
          first = slots.first[:range]
          corrector.replace(first.join(slots.last[:range]), rebuild(sorted, first.column))
        end

        def stable_sort(slots)
          slots.each_with_index.sort_by { |slot, index| [slot[:rank], index] }.map(&:first)
        end

        def contiguous?(slots)
          slots.each_cons(2).all? do |previous, following|
            processed_source.buffer.source[previous[:range].end_pos...following[:range].begin_pos].strip.empty?
          end
        end

        def rebuild(sorted, column)
          source = +sorted.first[:range].source
          sorted.each_cons(2) do |previous, macro|
            source << separator(previous, macro) << (' ' * column) << macro[:range].source
          end
          source
        end

        # A blank line between groups and around multiline macros; macros of one group stay together.
        def separator(previous, macro)
          together = previous[:rank] == macro[:rank] && !multiline?(previous[:range]) && !multiline?(macro[:range])
          together ? "\n" : "\n\n"
        end

        def multiline?(range)
          range.source.include?("\n")
        end

        # The node with the comment lines right above it, so a comment moves with the macro it explains.
        def range_with_comments(node)
          line_begin = processed_source.buffer.line_range(first_comment_line(node)).begin_pos
          node.source_range.with(begin_pos: line_begin + node.source_range.column)
        end

        # The first line of the comment block right above the node, or the node's own first line.
        def first_comment_line(node)
          first_line = node.first_line
          processed_source.comments.select { |comment| comment.loc.line < first_line }.reverse_each do |comment|
            break unless comment.loc.line == first_line - 1 && own_line?(comment, node)

            first_line = comment.loc.line
          end
          first_line
        end

        # A comment alone on its line, indented like the macro.
        def own_line?(comment, node)
          comment.loc.column == node.source_range.column &&
            processed_source.lines[comment.loc.line - 1].strip.start_with?('#')
        end

        def rank_of(name)
          rank_by_macro[name.to_s]
        end

        def rank_by_macro
          @rank_by_macro ||= begin
            categories = cop_config['Categories'] || {}
            Array(cop_config['ExpectedOrder']).each_with_index.with_object({}) do |(category, rank), ranks|
              Array(categories[category]).each { |macro| ranks[macro.to_s] = rank }
            end
          end
        end
      end
    end
  end
end
