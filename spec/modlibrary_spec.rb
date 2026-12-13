require 'tmpdir'

RSpec.describe SteamHydra::ModLibrary do
  let(:strata) { 'https://mods.example.com' }
  let(:directory) { Dir.mktmpdir }
  let(:db_path) { "#{directory}/mod_library.db" }
  let(:listings) { {} }

  around do |example|
    original_sources = SteamHydra.config[:mod_sources]
    original_db = SteamHydra::ModLibrary.instance_variable_get(:@mod_db)
    example.run
    SteamHydra.set_cfg_value(:mod_sources, original_sources)
    SteamHydra::ModLibrary.instance_variable_set(:@mod_db, original_db)
  end

  before do
    %i[info warn error].each { |level| allow(SteamHydra::LOG).to receive(level) }
    use_sources(nil)
    # Every source lists nothing unless an example gives it mods. A nil listing is a source that cannot be reached.
    allow(SteamHydra::ThunderstoreAPI).to receive(:get_available_modlist) { |url| listings.fetch(url, []) }
  end

  after { FileUtils.rm_rf(directory) }

  def use_sources(order, hosts = strata)
    SteamHydra.set_cfg_value(:mod_sources, SteamHydra.mod_sources(order, hosts))
  end

  def listing_url(source)
    SteamHydra::MOD_SITES.fetch(source) { "#{source}/c/valheim/api/v1/package/" }
  end

  def package(full_name, *versions, rating: 0, dependencies: [], url: 'https://cdn.example.com/%s.zip')
    owner, _, name = full_name.rpartition('-')
    { 'name' => name, 'owner' => owner, 'full_name' => full_name, 'rating_score' => rating,
      'versions' => versions.map { |version| { 'version_number' => version, 'download_url' => format(url, version), 'dependencies' => dependencies, 'is_active' => true } } }
  end

  # Gives sources their mods and reads the lists of all of them.
  def refresh(mods_by_source)
    mods_by_source.each { |source, mods| listings[listing_url(source)] = mods }
    SteamHydra::ModLibrary.open_moddb(db_path)
    SteamHydra::ModLibrary.populate_game_mod_library(:valheim, true, false)
  end

  def find(name, **options)
    SteamHydra::ModLibrary.check_for_named_mod(name, **options)
  end

  describe 'a mod that several sources have' do
    before do
      refresh(strata => [package('Team-Mod', '1.0.0')], 'thunderstore' => [package('Team-Mod', '2.0.0', '1.0.0', '0.9.0')], 'hexium' => [package('Team-Mod', '3.0.0')])
    end

    it 'comes from strata first, even when another source has a newer version' do
      expect(find('Team-Mod')).to include(source: strata, target_version: '1.0.0')
    end

    it 'follows the configured order' do
      use_sources('hexium,thunderstore,strata')
      expect(find('Team-Mod')).to include(source: 'hexium', target_version: '3.0.0')
      use_sources('thunderstore')
      expect(find('Team-Mod')).to include(source: 'thunderstore', target_version: '2.0.0')
    end

    it 'comes from the next source when the pinned version is only there' do
      expect(find('Team-Mod', version: '0.9.0')).to include(source: 'thunderstore', target_version: '0.9.0', version_download_url: 'https://cdn.example.com/0.9.0.zip')
    end

    it 'is still tried at a pinned version no source lists, the cached lists can be out of date' do
      expect(find('Team-Mod', version: '4.0.0')).to include(source: strata, target_version: '4.0.0')
      expect(SteamHydra::LOG).to have_received(:warn).with(/No mod source lists version 4.0.0 of Team-Mod/)
    end

    it 'is found as a dependency with the same priority' do
      expect(SteamHydra::ModLibrary.check_for_named_mod_by_author('Mod', 'Team')).to include(source: strata)
      expect(SteamHydra::ModLibrary.check_for_named_mod_by_author('Mod', 'Other')).to be_nil
    end
  end

  describe 'matching names' do
    it 'prefers an exact name over a partial match on a higher priority source' do
      refresh(strata => [package('Team-ModExtras', '1.0.0', rating: 900)], 'hexium' => [package('Team-Mod', '2.0.0')])

      expect(find('Team-Mod')).to include(full_name: 'Team-Mod', source: 'hexium')
    end

    it 'picks the highest rated mod for a partial name, and then the source for that mod' do
      refresh(strata => [package('Fan-EpicLootTweaks', '1.0.0', rating: 2)], 'thunderstore' => [package('Author-EpicLoot', '2.0.0', rating: 800)], 'hexium' => [package('Author-EpicLoot', '2.0.0', rating: 9)])

      expect(find('EpicLoot')).to include(full_name: 'Author-EpicLoot', source: 'thunderstore')
      expect(SteamHydra::LOG).to have_received(:warn).with(/Multiple Mods detected/)
    end

    it 'recognises an author written in another case on another source' do
      refresh('thunderstore' => [package('korCaptain-Rift', '1.0.0')], 'hexium' => [package('KorCaptain-Rift', '1.1.0')])

      expect(find('KorCaptain-Rift')).to include(source: 'thunderstore')
      expect(find('korCaptain-Rift', version: '1.1.0')).to include(source: 'hexium')
    end

    it 'tells mods of one source apart that only differ in case' do
      refresh('thunderstore' => [package('Team-Better_Portal', '1.1.0'), package('Team-better_portal', '1.0.0')])

      expect(find('Team-Better_Portal')).to include(target_version: '1.1.0')
      expect(find('Team-better_portal')).to include(target_version: '1.0.0')
    end

    it 'finds nothing for an unknown mod' do
      refresh('thunderstore' => [package('Team-Mod', '1.0.0')])

      expect(find("Nobody-Nothing'")).to be_nil
    end
  end

  describe 'reading a mod list' do
    it 'takes the newest full release, wherever it is in the list' do
      refresh('hexium' => [package('Team-Mod', '1.0.9', '1.0.10', '1.1.0-beta.1')])

      expect(find('Team-Mod')).to include(target_version: '1.0.10', version_download_url: 'https://cdn.example.com/1.0.10.zip')
    end

    it 'takes the newest prerelease of a mod without a full release' do
      refresh('hexium' => [package('Team-Mod', '1.0.0-beta.2', '1.0.0-beta.10')])

      expect(find('Team-Mod')).to include(target_version: '1.0.0-beta.10')
    end

    it 'downloads from the configured address of a strata host, not from its public_url' do
      use_sources('strata', 'http://strata:8080')
      refresh('http://strata:8080' => [package('Team-Mod', '1.1.0', '1.0.0', url: 'http://localhost:8080/%s/download')])

      expect(find('Team-Mod', version: '1.0.0')[:version_download_url]).to eq('http://strata:8080/api/v2/communities/valheim/packages/Team/Mod/1.0.0/download')
    end

    it 'skips a mod whose name is not safe to use as a folder' do
      refresh(strata => [package('Team-Mod;reboot', '1.0.0'), package('Team-..', '1.0.0'), package('Team-Mod', '1.0.0')])

      expect(find('Team-')).to include(name: 'Mod')
      expect(SteamHydra::LOG).not_to have_received(:warn).with(/Multiple Mods/)
    end

    it 'keeps the cached list when the new one is not usable' do
      refresh(strata => [package('Team-Mod', '1.0.0')])
      refresh(strata => [package('Team-Mod', '2.0.0'), { 'unexpected' => true }])

      expect(SteamHydra::LOG).to have_received(:error).with(/could not be used/)
      expect(find('Team-Mod')).to include(target_version: '1.0.0')
    end

    it 'keeps the cached list when the source does not answer or lists nothing' do
      refresh(strata => [package('Team-Mod', '1.0.0')])

      [nil, []].each do |listing|
        refresh(strata => listing, 'thunderstore' => [package('Team-Mod', '2.0.0')])
        expect(find('Team-Mod')).to include(source: strata, target_version: '1.0.0')
      end
    end
  end

  describe 'a mod that is gone from a source' do
    before { refresh(strata => [package('Team-Mod', '1.0.0'), package('Team-Other', '1.0.0')]) }

    it 'comes from the next source that has it' do
      refresh(strata => [package('Team-Other', '1.0.0')], 'hexium' => [package('Team-Mod', '0.9.0')])

      expect(find('Team-Mod')).to include(source: 'hexium')
    end

    it 'is still found when no other source has it, so it is not removed from the server' do
      refresh(strata => [package('Team-Other', '1.0.0')])

      expect(find('Team-Mod')).to include(source: strata, target_version: '1.0.0')
    end

    it 'is not found once its host is no longer configured' do
      use_sources(nil, '')

      expect(find('Team-Mod')).to be_nil
    end
  end

  describe 'which lists are read' do
    it 'only reads the sources without a cached list when no update is asked for' do
      refresh({})
      use_sources(nil, "#{strata},https://new.example.com")

      expect(SteamHydra::ModLibrary.unread_sources.map { |source| source[:id] }).to eq(['https://new.example.com'])
      SteamHydra::ModLibrary.populate_game_mod_library(:valheim)

      expect(SteamHydra::ThunderstoreAPI).to have_received(:get_available_modlist).exactly(4).times
      expect(SteamHydra::ModLibrary.unread_sources).to be_empty
    end

    it 'does not read a list again within the cooldown' do
      refresh({})
      SteamHydra::ModLibrary.populate_game_mod_library(:valheim, true)

      expect(SteamHydra::ThunderstoreAPI).to have_received(:get_available_modlist).exactly(3).times
    end

    it 'counts a source that could not be reached as unread' do
      refresh(strata => nil)

      expect(SteamHydra::ModLibrary.unread_sources.map { |source| source[:id] }).to eq([strata])
    end
  end

  describe 'a mod db from before there were several sources' do
    before do
      db = SQLite3::Database.new(db_path)
      db.execute('CREATE TABLE modmanager_updates (name text UNIQUE, last_update int)')
      db.execute('CREATE TABLE valheim_thunderstore (name text, owner text, full_name text UNIQUE, package_url text, date_updated text, uuid4 text, current_version text, download_url text, dependencies text, rating int)')
      db.execute("INSERT INTO modmanager_updates VALUES ('valheim', 1000)")
      db.execute("INSERT INTO valheim_thunderstore VALUES ('Mod', 'Team', 'Team-Mod', '', '', NULL, '2.0.0', 'https://thunderstore.io/package/download/Team/Mod', 'Team-Dep-1.0.0', 5)")
      db.close
      SteamHydra::ModLibrary.open_moddb(db_path)
    end

    it 'keeps its thunderstore list, and only reads the other sources' do
      expect(find('Team-Mod')).to include(source: 'thunderstore', target_version: '2.0.0', dependencies: 'Team-Dep-1.0.0',
                                          version_download_url: 'https://thunderstore.io/package/download/Team/Mod/2.0.0/')
      expect(SteamHydra::ModLibrary.unread_sources.map { |source| source[:id] }).to eq([strata, 'hexium'])
    end

    it 'takes a pinned version from thunderstore, whose versions it does not know' do
      listings[listing_url('hexium')] = [package('Team-Mod', '1.0.0')]
      SteamHydra::ModLibrary.populate_game_mod_library(:valheim)

      expect(find('Team-Mod', version: '1.0.0')).to include(source: 'thunderstore', version_download_url: 'https://thunderstore.io/package/download/Team/Mod/1.0.0/')
      expect(SteamHydra::LOG).not_to have_received(:warn).with(/No mod source lists/)
    end

    it 'can be opened again, and still has the table an older version needs' do
      SteamHydra::ModLibrary.open_moddb(db_path)

      expect(find('Team-Mod')).to include(source: 'thunderstore')
      expect(SteamHydra::ModLibrary.check_for_table('valheim_thunderstore')).to be(true)
    end
  end
end
