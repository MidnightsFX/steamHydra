RSpec.describe 'SteamHydra.mod_sources' do
  before do
    allow(SteamHydra::LOG).to receive(:warn)
    allow(SteamHydra::LOG).to receive(:error)
  end

  def source_ids(order = nil, strata_hosts = nil)
    SteamHydra.mod_sources(order, strata_hosts).map { |source| source[:id] }
  end

  it 'uses thunderstore before hexium when nothing is set' do
    expect(source_ids).to eq(%w[thunderstore hexium])
    expect(source_ids('', '')).to eq(%w[thunderstore hexium])
  end

  it 'puts the strata hosts first, in the order they are listed' do
    expect(source_ids(nil, "https://b.example.com/ , http://strata:8080,\n https://b.example.com")).to eq(%w[https://b.example.com http://strata:8080 thunderstore hexium])
  end

  it 'follows the configured order and leaves out what is not in it' do
    expect(source_ids('Hexium, strata', 'https://mods.example.com')).to eq(%w[hexium https://mods.example.com])
    expect(source_ids('thunderstore')).to eq(%w[thunderstore])
  end

  it 'warns when strata hosts are set but not used' do
    expect(source_ids('thunderstore', 'https://mods.example.com')).to eq(%w[thunderstore])
    expect(SteamHydra::LOG).to have_received(:warn).with(/the Strata hosts are not used/)
  end

  it 'keeps a path the host is served under' do
    source = SteamHydra.mod_sources('strata', 'https://example.com/mods/').first
    expect(source[:listing_url]).to eq('https://example.com/mods/c/valheim/api/v1/package/')
  end

  { 'a misspelled source' => ['strata,thunderstor'], 'only strata without a host' => ['strata', ''] }.each do |description, settings|
    it "stops on #{description}" do
      expect { SteamHydra.mod_sources(*settings) }.to raise_error(SystemExit)
      expect(SteamHydra::LOG).to have_received(:error).with(/ModSources/)
    end
  end

  ['mods.example.com', 'ftp://mods.example.com', 'https://', 'https://user:pass@mods.example.com', 'https://mods.example.com?a=1', 'https://bad host'].each do |host|
    it "stops on the strata host #{host}" do
      expect { SteamHydra.mod_sources(nil, host) }.to raise_error(SystemExit)
      expect(SteamHydra::LOG).to have_received(:error).with(/StrataHosts entry/)
    end
  end
end
