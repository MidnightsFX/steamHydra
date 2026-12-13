RSpec.describe SteamHydra::SteamQueries do
  before do
    SteamHydra.check_and_set_server('Valheim')
    SteamHydra.set_cfg_value(:port, 2456)
    allow(SteamHydra::LOG).to receive(:warn)
  end

  def stub_query_answer(players)
    server = instance_double(SourceServer, init: nil, update_server_info: nil, server_info: { number_of_players: players })
    allow(SourceServer).to receive(:new).with('0.0.0.0', 2457).and_return(server)
  end

  it 'reports players when the query says some are connected' do
    stub_query_answer(2)

    expect(SteamHydra::SteamQueries.check_for_active_players).to be(true)
    expect(SteamHydra::LOG).not_to have_received(:warn)
  end

  it 'reports an empty server when the query says nobody is connected' do
    stub_query_answer(0)

    expect(SteamHydra::SteamQueries.check_for_active_players).to be(false)
    expect(SteamHydra::LOG).not_to have_received(:warn)
  end

  it 'says so when it cannot get an answer, which is always the case on an unlisted server' do
    allow(SourceServer).to receive(:new).and_raise(SteamCondenser::TimeoutError)

    expect(SteamHydra::SteamQueries.check_for_active_players).to be(false)
    expect(SteamHydra::LOG).to have_received(:warn).with(/Could not read the player count from port 2457/)
  end
end
