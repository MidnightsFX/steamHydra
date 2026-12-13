# This setup is designed for local builds and testing
# If you are building this yourself, build the gem first with rake build

FROM ruby:3.4-slim-trixie

# libatomic1 and libpulse are for Valheim's crossplay library, lib32gcc-s1 is for steamcmd, procps and unzip are used by steamhydra.
# Recommended packages are skipped because libpulse0 recommends a full set of audio and video codecs.
RUN apt-get update \
     && apt-get -y upgrade \
     && apt-get -y install --no-install-recommends \
         ca-certificates \
         curl \
         lib32gcc-s1 \
         libatomic1 \
         libpulse-mainloop-glib0 \
         libpulse0 \
         procps \
         unzip \
     && rm -rf /var/lib/apt/lists/*

WORKDIR /steamcmd
RUN curl -sqL "https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz" | tar zxvf -

COPY pkg/steamhydra-0.1.1.gem /gem/
RUN gem install --no-document /gem/steamhydra-0.1.1.gem

# Use a persistent volume for game data, setup, saves and backups
VOLUME /server/

WORKDIR /server
ENTRYPOINT ["steamhydra"]
