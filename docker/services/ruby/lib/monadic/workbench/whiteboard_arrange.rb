# frozen_string_literal: true

module Monadic
  module Workbench
    # The order of a diagram's nodes, for WhiteboardLayout.layout!: the rank
    # of each (its column, or row), the order within a rank, and where each
    # one's middle goes across the ranks. Ranks follow the arrows, those that
    # close a loop left out; a plain line joins two of one rank (with no
    # arrow at all, lines lead on as arrows do). Within a rank, nodes are
    # ordered to have few lines cross, and stand level with what they join.
    module WhiteboardArrange
      SWEEPS = 8
      # Times the middles are set level, over and back.
      LEVELINGS = 40
      # Middles this near each other are set the same, for straight lines.
      SNAP = 4

      module_function

      # The ids by rank, in order: [[id, ...], ...]. arrows and lines: [from,
      # to] ids, those of others left out.
      def ranks(ids, arrows, lines)
        known = ->(pairs) { pairs.select { |a, b| a != b && ids.include?(a) && ids.include?(b) }.uniq }
        arrows = known.call(arrows)
        lines = known.call(lines)
        arrows, lines = lines, [] if arrows.empty?
        level = levels(ids, arrows, lines)
        order(ids.group_by { |id| level[id] }.sort.map(&:last), arrows + lines)
      end

      # The rank of each id: nodes joined by plain lines go as one; each is
      # one after the farthest it is led to from, and a first one stands
      # just before what it leads to.
      def levels(ids, arrows, lines)
        head = ids.to_h { |id| [id, id] }
        find = ->(id) { id = head[id] until head[id] == id; id }
        lines.each { |a, b| head[find.call(b)] = find.call(a) }
        nodes = ids.map { |id| find.call(id) }.uniq
        after = nodes.to_h { |n| [n, []] }
        arrows.each do |a, b|
          a = find.call(a)
          b = find.call(b)
          after[a] |= [b] unless a == b
        end
        sorted = without_loops(nodes, after)
        level = nodes.to_h { |n| [n, 0] }
        sorted.each { |n| after[n].each { |m| level[m] = [level[m], level[n] + 1].max } }
        led_to = after.values.flatten.uniq
        (nodes - led_to).each { |n| level[n] = after[n].map { |m| level[m] }.min - 1 unless after[n].empty? }
        ids.to_h { |id| [id, level[find.call(id)]] }
      end

      # The nodes, each before those it leads to; the steps that close a
      # loop are taken out of after.
      def without_loops(nodes, after)
        state = {}
        out = []
        nodes.each do |root|
          next if state[root]

          state[root] = :open
          stack = [[root, after[root].dup]]
          until stack.empty?
            node, left = stack.last
            step = left.shift
            if step.nil?
              state[node] = :done
              out.unshift(node)
              stack.pop
            elsif state[step] == :open
              after[node].delete(step)
            elsif state[step].nil?
              state[step] = :open
              stack << [step, after[step].dup]
            end
          end
        end
        out
      end

      # The ranks with each one's nodes ordered by the middle of those they
      # join, over and back; the order with the fewest crossings is kept.
      def order(ranks, links)
        joined = neighbors(links)
        best = ranks
        fewest = crossings(ranks, links)
        SWEEPS.times do |i|
          break if fewest.zero?

          ranks = ranks.map(&:dup)
          at = places(ranks)
          (i.even? ? ranks.each_index.to_a : ranks.each_index.to_a.reverse).each do |r|
            ranks[r] = ranks[r].each_with_index.sort_by do |id, k|
              near = joined[id].map { |other| at[other][1] }
              [near.empty? ? at[id][1] : near.sum / near.size, k]
            end.map(&:first)
            at.merge!(places([ranks[r]]).transform_values { |_, y| [r, y] })
          end
          count = crossings(ranks, links)
          best, fewest = ranks, count if count < fewest
        end
        best
      end

      def neighbors(links)
        links.each_with_object(Hash.new { |h, k| h[k] = [] }) do |(a, b), out|
          out[a] << b
          out[b] << a
        end
      end

      # Each id's rank, and its place in it from 0 to 1.
      def places(ranks)
        ranks.each_with_index.flat_map do |ids, r|
          ids.each_with_index.map { |id, k| [id, [r, (k + 0.5) / ids.size]] }
        end.to_h
      end

      # How many pairs of links between the same two ranks cross.
      def crossings(ranks, links)
        at = places(ranks)
        spans = links.map { |a, b| [at[a], at[b]].sort }.reject { |a, b| a[0] == b[0] }
        spans.group_by { |a, b| [a[0], b[0]] }.values.sum do |group|
          group.combination(2).count { |(a, b), (c, d)| ((a[1] - c[1]) * (b[1] - d[1])).negative? }
        end
      end

      # The middle of each id across the ranks: level with the middle of
      # those it joins as far as its rank's order and gap allow. size: each
      # id's, across.
      def middles(ranks, links, size, gap)
        joined = neighbors(links)
        rank = places(ranks).transform_values(&:first)
        at = {}
        ranks.each do |ids|
          edge = -(ids.sum { |id| size[id] } + (gap * (ids.size - 1))) / 2.0
          ids.each do |id|
            at[id] = edge + (size[id] / 2.0)
            edge += size[id] + gap
          end
        end
        LEVELINGS.times do |i|
          (i.even? ? ranks : ranks.reverse).each do |ids|
            wanted = ids.map do |id|
              near = joined[id].reject { |other| rank[other] == rank[id] }
              near.empty? ? at[id] : near.sum { |other| at[other] } / near.size
            end
            at.merge!(ids.zip(spread(ids, wanted, size, gap)).to_h)
          end
        end
        ranks.flatten.each do |id|
          before = joined[id].select { |other| rank[other] < rank[id] && (at[other] - at[id]).abs <= SNAP }
          at[id] = at[before.min_by { |other| (at[other] - at[id]).abs }] unless before.empty?
        end
        at
      end

      # The middles nearest to wanted that keep the order and the gap: each
      # run of nodes that would meet moves as one, to the mean of its wants.
      def spread(ids, wanted, size, gap)
        offsets = [0.0]
        ids.each_cons(2) { |a, b| offsets << (offsets.last + ((size[a] + size[b]) / 2.0) + gap) }
        runs = []
        wanted.zip(offsets).each do |want, offset|
          runs << [want - offset, 1]
          while runs.size > 1 && runs[-2][0] > runs[-1][0]
            value, count = runs.pop
            before, many = runs.pop
            runs << [((before * many) + (value * count)) / (many + count), many + count]
          end
        end
        runs.flat_map { |value, count| [value] * count }.zip(offsets).map(&:sum)
      end
    end
  end
end
