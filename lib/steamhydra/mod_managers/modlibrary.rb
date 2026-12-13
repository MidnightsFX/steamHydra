require "sqlite3"

module SteamHydra
  # Caches the mod lists of the mod sources, and looks mods up in them
  module ModLibrary

    # A source is not asked for its list again within this many seconds.
    MODLIST_REFRESH_COOLDOWN = 300

    @mod_db = nil

    def self.set_create_moddb_persisted_cache()
      return if (SteamHydra.config[:modded] == false)

      persisted_db = "/server/.steamhydra_cache/mod_library.db"
      unless File.exist?(persisted_db)
        FileManipulator.ensure_file("/server/.steamhydra_cache/")
        FileUtils.cp("#{SteamHydra::FileManipulator.gem_resource_location}/steamhydra/cache/mod_library.db", persisted_db)
      end
      ModLibrary.open_moddb(persisted_db)
    end

    def self.set_internal_moddb()
      ModLibrary.open_moddb("#{SteamHydra::FileManipulator.gem_resource_location}/steamhydra/cache/mod_library.db")
    end

    def self.open_moddb(path)
      @mod_db = SQLite3::Database.new(path, results_as_hash: true)
      ModLibrary.create_modtables_if_missing()
    end

    def self.create_modtables_if_missing()
      @mod_db.execute("CREATE TABLE IF NOT EXISTS modmanager_updates (name text UNIQUE, last_update int);")
      return if ModLibrary.check_for_table('valheim_mods')

      @mod_db.transaction do
        # download_url holds {version} in place of the version. versions is null when it is not known which ones exist.
        @mod_db.execute <<-SQL
          CREATE TABLE valheim_mods (
            source text,
            name text,
            owner text,
            full_name text,
            current_version text,
            versions text,
            download_url text,
            dependencies text,
            rating int,
            listed int,
            UNIQUE (source, full_name)
          );
        SQL
        if ModLibrary.check_for_table('valheim_thunderstore')
          # The mod db of a version that only knew thunderstore. Its table is left in place, so going back to that version still works.
          @mod_db.execute("INSERT INTO valheim_mods SELECT 'thunderstore', name, owner, full_name, current_version, NULL, download_url || '/{version}/', dependencies, rating, 1 FROM valheim_thunderstore")
          @mod_db.execute("INSERT INTO modmanager_updates SELECT 'thunderstore', last_update FROM modmanager_updates WHERE name = 'valheim'")
        end
      end
    end

    def self.sources()
      return SteamHydra.config[:mod_sources] || SteamHydra.mod_sources
    end

    # Reads the mod lists of the sources that have none cached yet, or of all of them with require_update.
    def self.populate_game_mod_library(game, require_update = false, recent_update = true)
      if game != :valheim
        LOG.warn("Invalid game (#{game}) passed to modmanager, please add support for the game before building its mod-library.")
        return
      end

      ModLibrary.sources.each do |source|
        last_update = ModLibrary.last_update_time(source)
        next if last_update && require_update == false
        if last_update && recent_update && (Time.now.to_i - last_update) < MODLIST_REFRESH_COOLDOWN
          LOG.info("The mod list of #{source[:id]} was updated within the last #{MODLIST_REFRESH_COOLDOWN / 60} minutes, skipping its update.")
          next
        end

        modlist = ThunderstoreAPI.get_available_modlist(source[:listing_url])
        if modlist.nil?
          LOG.warn("Could not update the mod list of #{source[:id]}, #{last_update ? 'using the cached one' : 'mods that only it has cannot be installed'}.")
          next
        end
        ModLibrary.store_modlist(source, modlist)
      end
    end

    def self.last_update_time(source)
      return @mod_db.get_first_value("SELECT last_update FROM modmanager_updates WHERE name = ?", [source[:id]])
    end

    # The sources whose mod list has never been read. Nothing is known about the mods they have.
    def self.unread_sources()
      return ModLibrary.sources.select { |source| ModLibrary.last_update_time(source).nil? }
    end

    def self.store_modlist(source, modlist)
      @mod_db.transaction do
        if modlist.empty?
          LOG.warn("#{source[:id]} does not list any mods, keeping what is cached for it.")
        else
          # Mods that are gone from the list are kept as a last resort. An installed mod that cannot be looked up gets removed from the server.
          @mod_db.execute("UPDATE valheim_mods SET listed = 0 WHERE source = ?", [source[:id]])
        end
        modlist.each do |entry|
          # The name becomes a folder and part of shell commands, all the sites only allow these characters in it.
          next unless entry["name"].match?(/\A\w+\z/)

          versions = entry["versions"].select { |version| version["is_active"] != false && Gem::Version.correct?(version["version_number"]) }
          next if versions.empty?

          latest = ModLibrary.latest_version(versions)
          download_url = ModLibrary.download_url_template(source, entry, latest)
          # Keep to the versions the template is right for.
          version_numbers = versions.select { |version| source[:download_url] || download_url.sub('{version}', version["version_number"]) == version["download_url"] }
                                    .map { |version| version["version_number"] }
          @mod_db.execute("REPLACE INTO valheim_mods (source, name, owner, full_name, current_version, versions, download_url, dependencies, rating, listed)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1)", [source[:id], entry["name"], entry["owner"], entry["full_name"], latest["version_number"], version_numbers.join(","), download_url, (latest["dependencies"] || []).join(","), entry["rating_score"].to_i])
        end
        @mod_db.execute("REPLACE INTO modmanager_updates (name, last_update) VALUES (?, ?)", [source[:id], Time.now.to_i])
      end
      LOG.info("Updated the mod list of #{source[:id]}, it lists #{modlist.length} mods.")
    rescue => e
      LOG.error("The mod list of #{source[:id]} could not be used, keeping what is cached for it: #{e}")
    end

    # Hexium does not always list the newest version first, and has prereleases. Those only count for a mod without a full release.
    def self.latest_version(versions)
      return versions.max_by do |version|
        number = Gem::Version.new(version["version_number"])
        [number.prerelease? ? 0 : 1, number]
      end
    end

    def self.download_url_template(source, entry, latest)
      return latest["download_url"].sub(latest["version_number"], '{version}') unless source[:download_url]

      return source[:download_url].sub('{owner}', entry["owner"]).sub('{name}', entry["name"])
    end

    # Finds a mod by its full name or a part of it, and picks the source to download it from.
    def self.check_for_named_mod(modname, version: 'latest')
      matches = ModLibrary.search_mods("instr(lower(full_name), lower(?)) > 0", [modname])
      return nil if matches.empty?

      # Which mod is meant is settled before its source. Otherwise a mod that only contains the name wins by being on a higher priority source.
      full_name = modname
      if matches.none? { |mod| mod["full_name"].casecmp?(modname) }
        full_name = matches.max_by { |mod| [mod["listed"], mod["rating"].to_i] }["full_name"]
        available_modnames = matches.map { |mod| mod["full_name"] }.uniq(&:downcase)
        if available_modnames.length > 1
          LOG.warn("Multiple Mods detected when searching for #{modname}. Selected: #{full_name}")
          LOG.warn("Mods found when searching '#{modname}' : #{available_modnames}")
        end
      end
      return ModLibrary.select_source(matches, full_name, version)
    end

    def self.check_for_named_mod_by_author(modname, author, version: 'latest')
      full_name = "#{author}-#{modname}"
      return ModLibrary.select_source(ModLibrary.search_mods("full_name = ? COLLATE NOCASE", [full_name]), full_name, version)
    end

    def self.search_mods(condition, values)
      source_ids = ModLibrary.sources.map { |source| source[:id] }
      mods = @mod_db.execute("SELECT * FROM valheim_mods WHERE source IN (#{(['?'] * source_ids.length).join(',')}) AND #{condition}", source_ids + values)
      return mods.sort_by { |mod| [-mod["listed"], source_ids.index(mod["source"])] }
    end

    # Takes the mod from the highest priority source that has it, or that has the pinned version of it.
    def self.select_source(mods, full_name, version)
      # The same mod can be under a differently cased author on another site, while one site can have two mods that only differ in case.
      copies = mods.select { |mod| mod["full_name"].casecmp?(full_name) }
                   .group_by { |mod| mod["source"] }
                   .map { |_source, same_source| same_source.find { |mod| mod["full_name"] == full_name } || same_source.first }
      return nil if copies.empty?

      selected_mod = copies.first
      if version != 'latest'
        pinned_mod = copies.find { |mod| mod["versions"].nil? || mod["versions"].split(",").include?(version) }
        # The cached list can be older than the pinned version, so it is still worth a try.
        LOG.warn("No mod source lists version #{version} of #{full_name}, trying #{selected_mod['source']}.") if pinned_mod.nil?
        selected_mod = pinned_mod || selected_mod
      end

      target_version = version == 'latest' ? selected_mod["current_version"] : version
      return { name: selected_mod["name"], owner: selected_mod["owner"], full_name: selected_mod["full_name"], source: selected_mod["source"],
               dependencies: selected_mod["dependencies"], target_version: target_version,
               version_download_url: selected_mod["download_url"].sub('{version}', target_version) }
    end

    def self.check_for_table(table_name)
      return @mod_db.table_info(table_name).any?
    end
  end
end
