module SteamHydra
  module Notifications
    def self.SendMessage(message)
      return if SteamHydra.config.key?(:message_system) == false

      if (SteamHydra.config[:message_system] == :discord)
        SendMessageTodiscord(message)
      end
    end

    def self.SendMessageTodiscord(message)
      return if SteamHydra.config.key?(:discord) == false

      durl = URI.parse(SteamHydra.config[:discord])
      chunked_result = ""
      response = nil
      message.split("\n").each do |line|
        chunked_result += line + "\n"

        if (chunked_result.length > 1500)
          response = Request.make(
            host: "https://#{durl.host}",
            path: "#{durl.path}",
            headers: { "Content-Type" => "application/json" },
            method: :post,
            body: JSON.generate({"content": chunked_result})
          )
          chunked_result = ""
        end
      end
      # Send whatever remaining lines of the chunked response are that have not already been sent
      response = Request.make(
        host: "https://#{durl.host}",
        path: "#{durl.path}",
        headers: { "Content-Type" => "application/json" },
        method: :post,
        body: JSON.generate({"content": chunked_result})
      )
      return response
    end
  end
end