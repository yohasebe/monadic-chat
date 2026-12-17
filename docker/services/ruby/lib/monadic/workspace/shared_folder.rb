# frozen_string_literal: true

require 'securerandom'
require 'time'
require_relative 'ids'
require_relative 'ledger'
require_relative 'folders'
require_relative 'shared_folder_preview'
require_relative '../utils/environment'
require_relative '../utils/shared_fs'

module Monadic
  module Workspace
    # What the shared folder holds, for the page that shows it: one folder at
    # a time, each entry with its kind, size, what it is, whether it must not
    # be removed and whether a chat is using it. Read only; nothing here
    # changes a file.
    #
    # What an entry is comes from the ledger where the ledger says so (chat
    # folders, attachments' public copies) and otherwise only from its name,
    # reported as such: a name is never proof that a file is unused or safe
    # to remove. Links are listed as links and never followed.
    module SharedFolder
      class Invalid < StandardError; end

      # A random id kept in the shared folder. The desktop app reads it from
      # the folder it resolves on the host and acts on an entry only when it
      # matches, so it never acts on a different folder that happens to
      # have the same relative path.
      ROOT_ID_FILE = '.monadic-shared-root'
      ROOT_ID_LIMIT = 64
      # Folders whose names are kept for checking the spelling of entries.
      NAMES_CACHE_LIMIT = 32

      # Entries at the top of the shared folder that Monadic Chat or the
      # user's own setup reads: never offered for removal, nor anything in
      # them. The value says why (a code the page words in its language).
      PROTECTED = {
        'scripts' => 'user_scripts',
        'apps' => 'user_apps',
        'helpers' => 'user_apps',
        'services' => 'user_services',
        'compose_user.yml' => 'user_services',
        '.help-installation' => 'help_install',
        '.browser_session_id' => 'browser_session',
        'monadic-qdrant.tar.gz' => 'database_backup',
        'monadic-qdrant.tar.gz.enc' => 'database_backup',
        ROOT_ID_FILE => 'folder_id'
      }.freeze

      # Folders at the top whose contents are kept for a purpose.
      FOLDERS = {
        Folders::ROOT_DIRNAME => 'chat_folders',
        'auto_forge' => 'projects',
        'transcriptions' => 'transcriptions',
        'documents' => 'documents',
        'library' => 'library_sources'
      }.freeze

      GENERATED_EXTENSIONS = %w[
        .png .jpg .jpeg .gif .webp .svg .bmp .tiff
        .mp3 .wav .m4a .ogg .opus .flac .aac .mid .midi
        .mp4 .webm .mov .mkv
        .drawio .tex .vtt .srt .ipynb .html .pdf
      ].freeze

      # Files that look like what a tool leaves while working. A candidate
      # only: the user can name a file this way too.
      INTERMEDIATE_PATTERNS = [
        /\A\d{10}_[0-9a-f]{8}\.md\z/,   # text given to speech
        /\A\d{10}\.json\z/,             # notebook cells sent in one go
        /\Ajupyter_cells_\d{8}_\d{6}_[0-9a-f]{8}\.json\z/, # the same, as it is named now
        /\A\d{10}\.pdf\z/,              # a PDF copied for text extraction
        /\Apdf2text_[0-9a-f]{16}\.pdf\z/, # the same, as it was named later
        /\.md\.json\z/,                 # text extraction output
        /\Asyntree_\d+\./,              # syntax tree drawing steps
        /\.part-\d+\z/                  # a copy that was not finished
      ].freeze

      # Specs that need the user's shared folder name what they make there
      # with this prefix (spec/support/shared_folder_test_files.rb), and keep
      # scratch files in TEST_SCRATCH: both are test files for certain.
      TEST_PREFIX = 'monadic-test-'
      TEST_SCRATCH = '.test_tmp'

      # Names that specs used before they took TEST_PREFIX. A candidate only:
      # a user can name a file this way too.
      TEST_CANDIDATE_PATTERNS = [
        /\Atest_\d{10}_\d{1,4}\z/,                                  # a scratch folder
        /\Atest_(?:selenium|tikz|qtree|cjk|error)_\d{10}/,
        /\A(?:temp|test)_cells_\d{10}\.json\z/,
        /\Atest_text_\d{10}\.(?:md|mp3|wav|webm)\z/,
        /\Atest_(?:not_pdf|formats|json|all_pages|invalid_format)_\d{10}\./,
        /\Atest_(?:notebook|advanced)_\d{10}/,
        /\Atest_operations_/,
        /\Aintegration_test_\d{10}\.txt\z/
      ].freeze
      TEST_CANDIDATE_PROJECT = /\ATestApp_\d{10}\z/ # under auto_forge/

      # What the operating system or Jupyter leaves beside the user's files,
      # in any folder (names compared in lower case). Not listed, nor are
      # AppleDouble files (`._name`) and, at the top, the dot files of
      # PROTECTED, which Monadic Chat keeps for itself.
      SYSTEM_NAMES = %w[.ds_store .localized thumbs.db desktop.ini .ipynb_checkpoints].freeze

      PER_PAGE = 200

      module_function

      def data_root
        File.realpath(Monadic::Utils::Environment.data_path)
      end

      # The shared folder's id, made the first time it is asked for: the
      # one write this module does. The id is written to a file of its own
      # and then linked into place, so nobody reads a file still empty, and
      # two first requests end with one id.
      def root_id(root = data_root)
        path = File.join(root, ROOT_ID_FILE)
        unless File.exist?(path) || File.symlink?(path)
          temp = File.join(root, "#{ROOT_ID_FILE}.#{SecureRandom.hex(6)}")
          begin
            File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o644) { |f| f.write(SecureRandom.hex(16)) }
            File.link(temp, path)
          rescue Errno::EEXIST
            nil
          ensure
            File.unlink(temp) if File.exist?(temp)
          end
        end
        bytes = Monadic::Utils::SharedFs.in_dir(root, []) do |dir|
          file = Monadic::Utils::SharedFs.open_read(dir, ROOT_ID_FILE)
          begin
            file.read(ROOT_ID_LIMIT + 1).to_s
          ensure
            file.close
          end
        end
        raise Invalid, "#{ROOT_ID_FILE} is too large" if bytes.bytesize > ROOT_ID_LIMIT

        id = bytes.strip
        raise Invalid, "#{ROOT_ID_FILE} does not hold an id" unless id.match?(/\A[0-9a-f]{32}\z/)

        id
      rescue Monadic::Utils::SharedFs::Unsafe, Errno::ELOOP
        raise Invalid, "#{ROOT_ID_FILE} is not a plain file"
      end

      # The id, or why there is none (the folder may be read-only): the list
      # is shown either way, only showing entries on this computer needs it.
      def root_id_or_reason(root)
        [root_id(root), nil]
      rescue Invalid, SystemCallError => e
        [nil, e.is_a?(Invalid) ? e.message : e.class.name.split('::').last]
      end

      MAX_NAMES = 20_000 # names read from one folder for one listing

      SORTS = %w[name size modified].freeze
      AGES = [30, 90, 365].freeze # days, for "modified before"

      # One page of the folder at relative ("" for the shared folder itself).
      # live_chat_ids are the chats open in some tab; their folders are
      # reported as in use. sizes gives what the background count knows of
      # each folder's size. A folder with more than MAX_NAMES entries is
      # listed from the first MAX_NAMES read (truncated).
      #
      # query keeps the entries whose name holds it (any case), classes the
      # entries of those classifications; sort is name, size (largest first;
      # a folder not counted yet goes last) or modified (newest first), and
      # descending turns the order around. older_than_days (one of AGES)
      # keeps the entries last modified more than that many days (of 86,400
      # seconds) before the request. Without them the folder is listed by
      # name and only the page shown is looked at.
      def list(relative = '', page: 1, per_page: PER_PAGE, live_chat_ids: [], ledger: Ledger.default, sizes: nil,
               query: nil, classes: nil, sort: 'name', descending: false, older_than_days: nil, now: Time.now,
               all: false)
        root = data_root
        id, id_problem = root_id_or_reason(root) # made before the listing, so it is listed too
        parts = parts_of(relative)
        dir = folder_at(root, parts)
        names = []
        truncated = false
        Dir.each_child(dir) do |name|
          next if Monadic::Utils::SharedFs.being_written?(name) || system_entry?(parts, name)
          if names.size >= MAX_NAMES
            truncated = true
            break
          end
          names << name
        end
        names.sort!
        page = [page.to_i, 1].max
        per_page = per_page.to_i.clamp(1, 1000)
        index = ledger_index(ledger, live_chat_ids)
        sort = SORTS.include?(sort.to_s) ? sort.to_s : 'name'
        query = query.to_s.strip.downcase
        classes = Array(classes).map(&:to_s).reject(&:empty?)
        describe_one = ->(name) { describe(dir, parts, name, index, sizes, reveal: !id.nil?) }
        total = names.size
        # The name filter needs no look at the entries.
        names = names.select { |n| n.downcase.include?(query) } unless query.empty?

        days = older_than_days.to_s.empty? ? nil : AGES.find { |a| a.to_s == older_than_days.to_s }
        raise Invalid, "older_than_days must be one of #{AGES.join(', ')}" if days.nil? && !older_than_days.to_s.empty?

        before = days && (now.utc - (days * 86_400))
        if classes.empty? && sort == 'name' && before.nil? && !all
          names.reverse! if descending
          matched = names.size
          items = (names.slice((page - 1) * per_page, per_page) || []).map(&describe_one).compact
        else
          # Sizes are looked up (and folders queued for counting) only when
          # the order needs them; the page shown gets them in any case.
          looked = names.map { |n| describe(dir, parts, n, index, sort == 'size' || all ? sizes : nil, reveal: !id.nil?) }.compact
          looked = looked.select { |i| classes.include?(i[:classification]) } unless classes.empty?
          looked = looked.select { |i| Time.iso8601(i[:modified_at]) < before } if before
          looked = sort_items(looked, sort)
          looked.reverse! if descending
          matched = looked.size
          shown = all ? looked : (looked.slice((page - 1) * per_page, per_page) || [])
          items = sort == 'size' || all ? shown : shown.map { |i| describe_one.call(i[:name]) }.compact
        end

        { root_id: id, root_id_problem: id_problem, path: parts.join('/'), total: total, matched: matched,
          chat_root: Monadic::Utils::Environment::CONTAINER_DATA_PATH,
          truncated: truncated, page: page, per_page: per_page, items: items, ledger_readable: !index[:unreadable],
          listed_at: Time.now.utc.iso8601 }
      end

      # Every entry of the folder at relative that matches the search, the
      # kinds and the age (as in list) and may be moved to the trash, for
      # "choose all" across pages: path, kind and what is known of its size.
      # From the first MAX_NAMES names read (truncated tells).
      def matching(relative = '', live_chat_ids: [], ledger: Ledger.default, sizes: nil,
                   query: nil, classes: nil, older_than_days: nil, now: Time.now)
        known_only = sizes && KnownSizes.new(sizes)
        listing = list(relative, page: 1, per_page: 1, live_chat_ids: live_chat_ids, ledger: ledger, sizes: known_only,
                                 query: query, classes: classes, older_than_days: older_than_days, now: now,
                                 sort: 'modified', all: true)
        items = listing[:items].select { |i| i.dig(:capabilities, :trash) }
                               .map { |i| i.slice(:path, :kind, :bytes, :size_status) }
        { path: listing[:path], matched: listing[:matched], items: items, truncated: listing[:truncated] }
      end

      # Sizes as far as they are known, with no count queued.
      KnownSizes = Struct.new(:sizes) do
        def lookup(relative)
          sizes.respond_to?(:peek) ? sizes.peek(relative) : nil
        end
      end

      # What the background count knows of the given folders, without
      # listing anything (what the page asks for while counts finish).
      def sizes_of(relatives, sizes:)
        root = data_root
        Array(relatives).first(PER_PAGE).each_with_object({}) do |relative, out|
          parts = parts_of(relative)
          next if parts.empty?

          folder_at(root, parts)
          known = sizes.lookup(parts.join('/'))
          out[parts.join('/')] = known ? { bytes: known[:bytes], files: known[:files], size_status: known[:status], size_at: known[:at] } : { size_status: 'pending' }
        rescue Invalid
          out[relative.to_s] = { size_status: 'vanished' }
        end
      end

      # The relative path as its parts, refused when it could leave the
      # shared folder or name something other than a folder in it.
      def parts_of(relative)
        text = relative.to_s
        raise Invalid, 'the path is not text' if text.include?("\0") || text.include?('\\')
        return [] if text.empty?
        raise Invalid, 'the path is not relative' if text.start_with?('/')

        parts = text.split('/')
        raise Invalid, 'the path has an empty, . or .. part' if parts.any? { |p| p.empty? || p == '.' || p == '..' }

        raise Invalid, 'reserved package folder' if Monadic::Utils::SharedPathGuard.package_path?(parts.join('/'))

        parts
      end

      # The folder reached by parts from root, with no link at any level.
      def folder_at(root, parts)
        dir = root
        parts.each do |part|
          dir = File.join(dir, part)
          stat = File.lstat(dir)
          raise Invalid, 'the path goes through a link' if stat.symlink?
          raise Invalid, 'the path is not a folder' unless stat.directory?
        end
        dir
      rescue Errno::ENOENT, Errno::ENOTDIR
        raise Invalid, 'the folder is not there'
      end

      # size: largest first, entries without a known size last; modified:
      # newest first. Ties keep name order.
      def sort_items(items, sort)
        case sort
        when 'size'
          items.sort_by { |i| [i[:bytes] ? 0 : 1, -(i[:bytes] || 0), i[:name]] }
        when 'modified'
          items.sort_by { |i| [-Time.iso8601(i[:modified_at]).to_i, i[:name]] }
        else
          items
        end
      end

      def ledger_index(ledger, live_chat_ids)
        @index_mutex ||= Mutex.new
        index = @index_mutex.synchronize do
          stat = File.stat(ledger.path)
          key = [ledger.path, stat.dev, stat.ino, stat.size, stat.mtime.to_r, stat.ctime.to_r]
          if @index_key != key
            snapshot = ledger.snapshot
            by_dir = {}
            snapshot[:workspaces].each do |workspace_id, record|
              by_dir[record['relative_dir']] = record.merge('workspace_id' => workspace_id)
            end
            @index = { workspaces: by_dir, attachments: snapshot[:attachments] }
            @index_key = key
          end
          @index
        end
        index.merge(live: live_chat_ids.compact.to_a)
      rescue Errno::ENOENT
        { workspaces: {}, attachments: {}, live: live_chat_ids.compact.to_a }
      rescue Ledger::Unreadable, SystemCallError
        { workspaces: {}, attachments: {}, live: live_chat_ids.compact.to_a, unreadable: true }
      end

      def describe(dir, parts, name, index, sizes, reveal: true)
        path = File.join(dir, name)
        stat = File.lstat(path)
        relative = (parts + [name]).join('/')
        kind = if stat.symlink? then 'link'
               elsif stat.directory? then 'folder'
               elsif stat.file? then 'file'
               else 'other'
               end
        item = { name: name, path: relative, kind: kind, modified_at: stat.mtime.utc.iso8601 }
        item[:preview] = SharedFolderPreview.kind_for(name) if kind == 'file'
        item.merge!(size_of(kind, stat, relative, sizes))
        item.merge!(what_it_is(parts, name, kind, index))
        protected_reason = PROTECTED[top_name(parts.first || name)]
        item[:protected_reason] = protected_reason if protected_reason
        item[:busy_reason] ||= 'open_in_tab' if in_open_chat?(parts, item, index)
        item[:capabilities] = { reveal: reveal && %w[file folder].include?(kind),
                                trash: reveal && trashable?(kind, item, parts, index) }
        item
      rescue Errno::ENOENT
        nil # gone between the listing and the look
      end

      # Inside the folder of a chat open in a tab, or a playback copy of
      # that chat's attachment: removing it would break the chat.
      def in_open_chat?(parts, item, index)
        return true if item[:owner_chat_id] && index[:live].include?(item[:owner_chat_id])
        return false unless parts.first == Folders::ROOT_DIRNAME && parts.size >= 2

        record = index[:workspaces]["#{Folders::ROOT_DIRNAME}/#{parts[1]}"]
        !!(record && index[:live].include?(record['chat_id']))
      end

      # What may be moved to the system's trash: a file or folder that is not
      # protected (nor inside a protected entry), not in use, not one of the
      # folders kept for a purpose at the top (FOLDERS), and not a folder
      # that holds the folder of a chat open in a tab. Nothing may go while
      # the record cannot be read: what is in use cannot be told then. The
      # desktop app asks again (entry) just before it moves it.
      def trashable?(kind, item, parts, index)
        return false if index[:unreadable]
        return false unless %w[file folder].include?(kind)
        return false if item[:protected_reason] || item[:busy_reason]
        return false if parts.empty? && FOLDERS.key?(top_name(item[:name]))

        relative = item[:path]
        index[:workspaces].none? do |dir, record|
          dir.start_with?("#{relative}/") && index[:live].include?(record['chat_id'])
        end
      end

      # One entry, described as in a listing, for the desktop app's check
      # before it moves the entry to the trash. Invalid when the path is not
      # an entry of the shared folder reached without a link.
      def entry(relative, live_chat_ids: [], ledger: Ledger.default)
        parts = parts_of(relative)
        raise Invalid, 'the shared folder itself is not an entry' if parts.empty?

        root = data_root
        # Each part as the folder spells it: on a file system that ignores
        # case, "Apps" would reach "apps" and miss its protection.
        check_spelling!(root, parts)
        dir = folder_at(root, parts[0..-2])
        item = describe(dir, parts[0..-2], parts.last, ledger_index(ledger, live_chat_ids), nil)
        raise Invalid, 'the entry is not there' unless item

        item
      end

      # Each part must be a name its folder holds, spelled as the folder
      # lists it: on a file system that ignores case, "Conversations/<id>"
      # would reach a chat's folder without matching the ledger. A path the
      # system gives back for an open file can keep the spelling asked for
      # (a shared folder mounted into a container does), so the folders are
      # listed.
      def check_spelling!(root, parts)
        dir = root
        parts.each do |part|
          raise Invalid, 'the entry is not there' unless names_in(dir).include?(part)

          dir = File.join(dir, part)
        end
      rescue SystemCallError
        raise Invalid, 'the entry is not there'
      end

      # The names a folder holds, listed again only when the folder changed:
      # adding, removing or renaming an entry changes its modification and
      # status-change times. Choosing many entries of one folder then lists
      # it once.
      def names_in(dir)
        stat = File.lstat(dir)
        key = [stat.dev, stat.ino, stat.mtime.to_r, stat.ctime.to_r]
        @names_mutex ||= Mutex.new
        @names_mutex.synchronize do
          @names ||= {}
          cached = @names.delete(dir)
          names = cached && cached[0] == key ? cached[1] : Dir.children(dir).to_set
          @names[dir] = [key, names]
          @names.shift while @names.size > NAMES_CACHE_LIMIT
          names
        end
      end

      def size_of(kind, stat, relative, sizes)
        case kind
        when 'file' then { bytes: stat.size, size_status: 'complete' }
        when 'folder'
          known = sizes&.lookup(relative)
          known ? { bytes: known[:bytes], files: known[:files], size_status: known[:status], size_at: known[:at] } : { size_status: 'pending' }
        else { size_status: 'none' }
        end
      end

      # A top entry's name as PROTECTED and FOLDERS hold it. The shared folder
      # may be on a file system that ignores case, where `Apps` is the folder
      # read as `apps`.
      def top_name(name)
        name.to_s.downcase
      end

      def what_it_is(parts, name, kind, index)
        top = top_name(parts.first || name)
        return { classification: 'protected', classification_source: 'name' } if PROTECTED.key?(top)
        return { classification: 'test_file', classification_source: 'name' } if test_file?(parts, name)
        return { classification: 'test_candidate', classification_source: 'name' } if test_candidate?(parts, name)

        if parts.empty?
          return { classification: FOLDERS[top], classification_source: 'name' } if FOLDERS.key?(top) && kind == 'folder'

          return public_copy(name, index) if name.start_with?('pub_')
          return { classification: 'intermediate_candidate', classification_source: 'name' } if INTERMEDIATE_PATTERNS.any? { |re| re.match?(name) }
          return { classification: 'generated', classification_source: 'name' } if kind == 'file' && GENERATED_EXTENSIONS.include?(File.extname(name).downcase)

          return { classification: 'other', classification_source: 'none' }
        end

        if parts == [Folders::ROOT_DIRNAME]
          record = index[:workspaces]["#{Folders::ROOT_DIRNAME}/#{name}"]
          return { classification: 'chat_folder', classification_source: 'none' } unless record

          info = { classification: 'chat_folder', classification_source: 'ledger', owner_chat_id: record['chat_id'],
                   app_name: record['app_name'], created_at: record['created_at'] }
          info[:busy_reason] = 'open_in_tab' if index[:live].include?(record['chat_id'])
          return info
        end

        { classification: FOLDERS[top] || 'other', classification_source: FOLDERS.key?(top) ? 'name' : 'none' }
      end

      def system_entry?(parts, name)
        return true if parts.size == 2 && Monadic::Utils::SharedPathGuard.package_path?((parts + [name]).join('/'))

        lower = name.downcase
        SYSTEM_NAMES.include?(lower) || name.start_with?('._') ||
          (parts.empty? && name.start_with?('.') && PROTECTED.key?(lower))
      end

      def test_file?(parts, name)
        ([name] + parts).any? { |n| n.start_with?(TEST_PREFIX) } || (parts.first || name) == TEST_SCRATCH
      end

      def test_candidate?(parts, name)
        return TEST_CANDIDATE_PATTERNS.any? { |re| re.match?(name) } if parts.empty?

        parts == ['auto_forge'] && TEST_CANDIDATE_PROJECT.match?(name)
      end

      # A pub_ file in the shared folder is an old copy for playback: what the
      # page plays now is a publication in the state folder, and no pub_ name
      # is served from the shared folder. pub_<attachment id>.<ext> is tied to
      # its chat when the ledger has the attachment; any other pub_ file is a
      # copy whose chat is not known.
      def public_copy(name, index)
        id = name[/\Apub_(a_[a-z0-9]{16})\./, 1]
        record = id && Ids.valid?(:attachment, id) ? index[:attachments][id] : nil
        return { classification: 'public_copy', classification_source: 'name' } unless record

        { classification: 'public_copy', classification_source: 'ledger', owner_chat_id: record['chat_id'] }
      end
    end
  end
end
